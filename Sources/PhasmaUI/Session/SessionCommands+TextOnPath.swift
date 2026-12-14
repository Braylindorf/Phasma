// OWNER: Authoring workstream (B2). Layer ▸ Text ▸ Create Text on Path and Remove Text from Path:
// `TextLayerData.pathOptions` binds a text layer's characters to one of its own masks. With a mask of the
// layer selected that mask is used; otherwise a path-only mask (mode None, so it cuts nothing) is added,
// shaped as an arch under the text, as After Effects' text tool does. One undoable step each.
import Foundation
import PhasmaCore

extension EditorSession {
    /// The editable selected text layers.
    var selectedTextLayers: [Layer] { editableLayers.filter { $0.source.text != nil } }

    public var textOnPathProblem: String? {
        if let problem = layerProblem { return problem }
        return selectedTextLayers.isEmpty ? "Select a text layer first." : nil
    }

    public var removeTextFromPathProblem: String? {
        if let problem = textOnPathProblem { return problem }
        return selectedTextLayers.contains { $0.source.text?.pathOptions != nil } ? nil : "The selected text isn't on a path."
    }

    /// Puts each selected text layer's characters on a path: its selected mask, or a new path-only
    /// mask arching under the text. Selects the masks used. Returns their ids.
    @discardableResult
    public func createTextOnPath() -> [UUID] {
        guard textOnPathProblem == nil, let compositionID = activeCompositionID else {
            statusMessage = textOnPathProblem
            return []
        }
        let time = currentTime
        let evaluator = preview.evaluator
        let chosen = Dictionary(grouping: selectedMasks, by: \.layerID)
        var plans: [UUID: (mask: Mask, isNew: Bool)] = [:]
        for layer in selectedTextLayers {
            if let mask = chosen[layer.id].flatMap({ masks in layer.masks.first { m in masks.contains { $0.mask.id == m.id } } }) {
                plans[layer.id] = (mask, false)
            } else {
                let bounds = evaluator.contentBounds(of: layer.id, in: compositionID, at: time)
                var mask = Mask(name: Self.uniqueMaskName("Text Path", in: layer), path: Self.arch(under: bounds), mode: .none)
                mask.label = layer.label
                plans[layer.id] = (mask, true)
            }
        }
        guard editComposition("Create Text on Path", { comp in
            for (layerID, plan) in plans {
                comp.updateLayer(layerID) { layer in
                    if plan.isNew { layer.masks.append(plan.mask) }
                    guard case .text(var data) = layer.source else { return }
                    if data.pathOptions == nil { data.pathOptions = TextPathOptions(maskID: plan.mask.id) } else { data.pathOptions?.maskID = plan.mask.id }
                    layer.source = .text(data)
                }
            }
        }) else { return [] }
        var next = selection
        next.maskIDs = Set(plans.values.map(\.mask.id))
        selection = next
        return plans.values.map(\.mask.id)
    }

    /// Lets the selected text layers' characters go back to lines (or their box). The mask stays.
    public func removeTextFromPath() {
        guard removeTextFromPathProblem == nil else { statusMessage = removeTextFromPathProblem; return }
        let ids = Set(selectedTextLayers.filter { $0.source.text?.pathOptions != nil }.map(\.id))
        editComposition("Remove Text from Path") { comp in
            for id in ids {
                comp.updateLayer(id) { layer in
                    guard case .text(var data) = layer.source else { return }
                    data.pathOptions = nil
                    layer.source = .text(data)
                }
            }
        }
    }

    /// An open arch whose ends sit at the bottom of `bounds` (the text's own pixels), a fifth wider
    /// than the text, rising by a fifth of its width in the middle.
    static func arch(under bounds: Rect) -> BezierPath {
        let width = bounds.isEmpty ? 400 : max(bounds.width * 1.2, 40)
        let center = bounds.isEmpty ? Vec2(0, 0) : Vec2(bounds.x + bounds.width / 2, bounds.y + bounds.height)
        let rise = width / 5
        // A cubic through both ends whose middle is `rise` above them: B(½) = (P0 + 3C1 + 3C2 + P1) / 8.
        let lift = rise * 4 / 3
        let left = PathVertex(Vec2(center.x - width / 2, center.y), inTangent: .zero, outTangent: Vec2(width / 4, -lift))
        let right = PathVertex(Vec2(center.x + width / 2, center.y), inTangent: Vec2(-width / 4, -lift), outTangent: .zero)
        return BezierPath(vertices: [left, right], isClosed: false)
    }

    static func uniqueMaskName(_ base: String, in layer: Layer) -> String {
        let names = Set(layer.masks.map(\.name))
        return names.contains(base) ? Project.nextName(base, among: names) : base
    }
}
