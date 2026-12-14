// OWNER: Authoring workstream (B2). The one place the interface writes an expression that reads another
// property — the pick whip, Effect Controls' "Copy Expression Reference", the controller commands — in
// After Effects' words: `thisComp.layer("Controller").effect("Slider Control")("Slider")`,
// `transform.position`, `mask("Mask 1").maskFeather`. Names go in as JavaScript string literals with
// quotes, backslashes and line breaks escaped, and a name that doesn't pick exactly one item where the
// expression interpreter looks it up (the comparison ignores case and spaces) is written by index
// instead (`thisComp.layer(3)`, `effect(2)`), so duplicate names never select the wrong item.
import Foundation
import PhasmaCore

public enum ExpressionReference {
    /// The expression that reads the property at `path` of `layerID` in `composition`, as written by an
    /// expression on `fromLayerID` (nil: on a property of another layer). On the same layer the
    /// reference starts at the layer (`effect("Slider Control")("Slider")`); otherwise at
    /// `thisComp.layer(…)`, or at `comp("Name").layer(…)` when `fromComposition` is another composition
    /// (nil when that composition's name isn't unique in `project`). Nil when the path isn't a property
    /// of the layer.
    public static func write(to path: PropertyPath, of layerID: UUID, in composition: Composition,
                             from fromLayerID: UUID? = nil, fromComposition: UUID? = nil, project: Project? = nil) -> String? {
        guard let layer = composition.layer(layerID), let index = composition.layers.firstIndex(where: { $0.id == layerID }) else { return nil }
        guard let chain = nodeChain(to: path, in: layer.propertyTree()), let leaf = chain.last, leaf.node.spec != nil else { return nil }

        var text: String
        if fromLayerID == layerID && (fromComposition == nil || fromComposition == composition.id) {
            text = ""
        } else {
            let compPart: String
            if let fromComposition, fromComposition != composition.id {
                guard let project, project.compositions.filter({ normalized($0.name) == normalized(composition.name) }).count == 1 else { return nil }
                compPart = "comp(\(literal(composition.name)))"
            } else {
                compPart = "thisComp"
            }
            let unique = composition.layers.filter { normalized($0.name) == normalized(layer.name) }.count == 1
            text = "\(compPart).layer(\(unique && !layer.name.isEmpty ? literal(layer.name) : String(index + 1)))"
        }
        func member(_ name: String) { text += text.isEmpty ? name : ".\(name)" }

        let top = chain[0]
        var rest = chain.dropFirst()
        switch top.node.path.last {
        case "transform":
            member("transform")
        case "text":
            member("text")
        case "effects", "masks", "contents":
            // effect(…), mask(…), content(…) name the item inside the group.
            guard let item = rest.first else { return nil }
            rest = rest.dropFirst()
            let method = ["effects": "effect", "masks": "mask", "contents": "content"][top.node.path.last ?? ""] ?? "effect"
            member("\(method)(\(token(for: item)))")
            if method == "mask", let leafStep = rest.first, rest.count == 1, let name = maskMembers[leafStep.node.path.last ?? ""] {
                member(name)
                return text
            }
        default:
            // Groups an expression reaches by name from the layer (After Effects' spelling).
            let names = ["audio": "audio", "timeRemap": "timeRemap", "camera": "cameraOption"]
            guard let name = top.node.path.last.flatMap({ names[$0] }) else { return nil }
            member(name)
            if name == "timeRemap" { return text }
        }
        let callsByName = top.node.path.last == "effects" || top.node.path.last == "contents"
        for step in rest {
            if !callsByName, let id = step.node.path.last, isIdentifier(id), matches(normalized(id), in: step.siblings) == [step.position] {
                member(id)
            } else {
                text += "(\(token(for: step)))"
            }
        }
        return text
    }

    /// A JavaScript string literal holding `name` exactly.
    public static func literal(_ name: String) -> String {
        var out = "\""
        for scalar in name.unicodeScalars {
            switch scalar {
            case "\"": out += "\\\""
            case "\\": out += "\\\\"
            case "\n": out += "\\n"
            case "\r": out += "\\r"
            case "\t": out += "\\t"
            case "\u{2028}": out += "\\u2028"
            case "\u{2029}": out += "\\u2029"
            default:
                if scalar.value < 0x20 || scalar.value == 0x7F { out += String(format: "\\u%04X", scalar.value) }
                else { out.unicodeScalars.append(scalar) }
            }
        }
        return out + "\""
    }

    // MARK: Internals

    private static let maskMembers = ["path": "maskPath", "feather": "maskFeather", "opacity": "maskOpacity", "expansion": "maskExpansion"]

    private struct Step {
        var node: PropertyNode
        var siblings: [PropertyNode]
        /// 0-based position among `siblings`.
        var position: Int
    }

    /// The nodes from a top-level group down to `path`, each with its siblings.
    private static func nodeChain(to path: PropertyPath, in tree: [PropertyNode]) -> [Step]? {
        var chain: [Step] = []
        var level = tree
        while true {
            guard let position = level.firstIndex(where: { path.components.starts(with: $0.path.components) && $0.path.components.count > (chain.last?.node.path.components.count ?? 0) }) else { return nil }
            let node = level[position]
            chain.append(Step(node: node, siblings: level, position: position))
            if node.path == path { return chain }
            level = node.children
        }
    }

    /// The interpreter compares names and ids without case or spaces, and takes a number as a 1-based index.
    private static func normalized(_ s: String) -> String { String(s.lowercased().filter { !$0.isWhitespace }) }

    /// The positions of the siblings a lookup token picks (by display name or id).
    private static func matches(_ token: String, in siblings: [PropertyNode]) -> [Int] {
        siblings.indices.filter { normalized(siblings[$0].name) == token || normalized(siblings[$0].path.last ?? "") == token }
    }

    /// `"Name"` when the name picks exactly this item, else its 1-based index.
    private static func token(for step: Step) -> String {
        let name = step.node.name
        let key = normalized(name)
        if !key.isEmpty, Int(key) == nil, matches(key, in: step.siblings) == [step.position] { return literal(name) }
        return String(step.position + 1)
    }

    private static func isIdentifier(_ s: String) -> Bool {
        guard let first = s.unicodeScalars.first, first == "_" || first == "$" || CharacterSet.letters.contains(first) else { return false }
        return s.unicodeScalars.allSatisfy { $0 == "_" || $0 == "$" || CharacterSet.alphanumerics.contains($0) } && s.unicodeScalars.allSatisfy(\.isASCII)
    }
}

extension EditorSession {
    /// The expression that reads `path` of `layerID` in the active composition, written for an
    /// expression on `fromLayerID` (the pick whip's target layer; nil for any other layer). See
    /// `ExpressionReference.write`.
    public func expressionReference(to path: PropertyPath, of layerID: UUID, from fromLayerID: UUID? = nil) -> String? {
        guard let composition else { return nil }
        return ExpressionReference.write(to: path, of: layerID, in: composition, from: fromLayerID)
    }

    /// The pick whip: `target`'s property follows `source`'s (an expression reading it), one undoable
    /// step ("Add Expression"). Refused with a sentence when the two are the same property or the
    /// values differ in size (a colour can't drive a position).
    @discardableResult
    public func linkProperty(_ target: PropertyPath, of targetLayer: UUID, to source: PropertyPath, of sourceLayer: UUID) -> Bool {
        guard let composition, let to = composition.layer(targetLayer)?.property(at: target),
              let from = composition.layer(sourceLayer)?.property(at: source) else { statusMessage = CommandReason.noProperty; return false }
        guard !(target == source && targetLayer == sourceLayer) else { statusMessage = "A property can't follow itself."; return false }
        guard let reference = expressionReference(to: source, of: sourceLayer, from: targetLayer) else {
            statusMessage = "That property can't be read by an expression."
            return false
        }
        guard from.kind == to.kind || (from.base.components?.count).map({ $0 == to.base.components?.count }) == true else {
            statusMessage = "That property's value can't drive this one."
            return false
        }
        return editComposition("Add Expression") { $0.setExpression(ExpressionSource(reference), on: target, layer: targetLayer) }
    }
}
