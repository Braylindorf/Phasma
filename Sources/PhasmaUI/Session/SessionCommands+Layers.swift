// OWNER: Shell workstream (W8). The Layer menu: new layers, delete, duplicate, split, precompose,
// parenting and mattes, stacking order, switches, labels, names, blend modes, time commands,
// transform commands, align and distribute, selection, and markers. One undo step each.
import Foundation
import PhasmaCore
import PhasmaEngine

/// What Layer ▸ New ▸ Solid makes.
public struct SolidSettings: Hashable, Sendable {
    public var name: String
    public var size: PixelSize
    public var color: RGBAColor
    public init(name: String, size: PixelSize, color: RGBAColor) {
        self.name = name
        self.size = size
        self.color = color
    }
}

/// The layer switches the Layer ▸ Switches menu toggles.
public enum LayerSwitch: String, CaseIterable, Sendable {
    case video, audio, solo, lock, shy, motionBlur, threeD, adjustment, guide, effects, preserveTransparency, collapse

    public var title: String {
        switch self {
        case .video: "Video"
        case .audio: "Audio"
        case .solo: "Solo"
        case .lock: "Lock"
        case .shy: "Shy"
        case .motionBlur: "Motion Blur"
        case .threeD: "3D Layer"
        case .adjustment: "Adjustment Layer"
        case .guide: "Guide Layer"
        case .effects: "Effects"
        case .preserveTransparency: "Preserve Transparency"
        case .collapse: "Collapse Transformations"
        }
    }

    public func isOn(_ layer: Layer) -> Bool {
        let s = layer.switches
        return switch self {
        case .video: s.isVisible
        case .audio: s.isAudible
        case .solo: s.isSolo
        case .lock: s.isLocked
        case .shy: s.isShy
        case .motionBlur: s.hasMotionBlur
        case .threeD: s.is3D
        case .adjustment: s.isAdjustment
        case .guide: s.isGuide
        case .effects: s.effectsEnabled
        case .preserveTransparency: s.preservesTransparency
        case .collapse: s.collapsesTransformations
        }
    }

    func set(_ on: Bool, on switches: inout LayerSwitches) {
        switch self {
        case .video: switches.isVisible = on
        case .audio: switches.isAudible = on
        case .solo: switches.isSolo = on
        case .lock: switches.isLocked = on
        case .shy: switches.isShy = on
        case .motionBlur: switches.hasMotionBlur = on
        case .threeD: switches.is3D = on
        case .adjustment: switches.isAdjustment = on
        case .guide: switches.isGuide = on
        case .effects: switches.effectsEnabled = on
        case .preserveTransparency: switches.preservesTransparency = on
        case .collapse: switches.collapsesTransformations = on
        }
    }
}

/// Align panel targets.
public enum AlignEdge: String, CaseIterable, Sendable {
    case left, horizontalCenter, right, top, verticalCenter, bottom

    public var title: String {
        switch self {
        case .left: "Left"
        case .horizontalCenter: "Horizontal Center"
        case .right: "Right"
        case .top: "Top"
        case .verticalCenter: "Vertical Center"
        case .bottom: "Bottom"
        }
    }

    var isHorizontal: Bool { [.left, .horizontalCenter, .right].contains(self) }

    func coordinate(of rect: Rect) -> Double {
        switch self {
        case .left: rect.minX
        case .horizontalCenter: rect.center.x
        case .right: rect.maxX
        case .top: rect.minY
        case .verticalCenter: rect.center.y
        case .bottom: rect.maxY
        }
    }
}

public enum AlignTarget: String, CaseIterable, Sendable {
    case selection, composition
    public var title: String { self == .selection ? "Selection" : "Composition" }
}

public enum FitMode: String, Sendable {
    case both, width, height
}

public enum MatteKind: String, CaseIterable, Sendable {
    case none, alpha, alphaInverted, luma, lumaInverted

    public var title: String {
        switch self {
        case .none: "No Track Matte"
        case .alpha: "Alpha Matte"
        case .alphaInverted: "Alpha Inverted Matte"
        case .luma: "Luma Matte"
        case .lumaInverted: "Luma Inverted Matte"
        }
    }
}

extension EditorSession {
    // MARK: New layers

    /// Layer ▸ New ▸ Solid with these settings.
    @discardableResult
    public func newSolid(_ settings: SolidSettings) -> UUID? {
        guard let composition else { return nil }
        let layer = Layer.solid(name: settings.name, color: settings.color, size: settings.size, in: composition)
        return insertNewLayer(layer, named: "New Solid") ? layer.id : nil
    }

    /// The settings a new solid starts from: the composition's size, a numbered name.
    public func defaultSolidSettings(color: RGBAColor = RGBAColor(red: 0.45, green: 0.45, blue: 0.45)) -> SolidSettings {
        let count = (composition?.layers.filter { if case .solid = $0.source { !$0.switches.isAdjustment } else { false } }.count ?? 0) + 1
        return SolidSettings(name: uniqueLayerName("Solid \(count)"), size: composition?.size ?? .hd1080, color: color)
    }

    @discardableResult
    public func newTextLayer(_ text: String = "Text", position: Vec2? = nil) -> UUID? {
        guard let composition else { return nil }
        var document = TextDocument(text: text, justification: .center)
        document.style.fontSize = max(24, Double(composition.size.height) / 12).rounded()
        let layer = Layer.text(document, name: uniqueLayerName(text.isEmpty ? "Text" : String(text.prefix(40))), position: position, in: composition)
        return insertNewLayer(layer, named: "New Text Layer") ? layer.id : nil
    }

    /// An empty shape layer (the shape tools draw into it), or one holding `item` with a fill.
    @discardableResult
    public func newShapeLayer(_ item: ShapeItem? = nil, fill: RGBAColor? = RGBAColor(red: 0.95, green: 0.6, blue: 0.2)) -> UUID? {
        guard let composition else { return nil }
        let count = composition.layers.filter { $0.source.shape != nil }.count + 1
        let data = item.map { ShapeLayerData.simple($0, fill: fill, name: "\($0.type.displayName) 1") } ?? ShapeLayerData()
        let layer = Layer.shape(data, name: uniqueLayerName("Shape Layer \(count)"), in: composition)
        return insertNewLayer(layer, named: "New Shape Layer") ? layer.id : nil
    }

    @discardableResult
    public func newNullObject() -> UUID? {
        guard let composition else { return nil }
        let count = composition.layers.filter { $0.source == .null }.count + 1
        let layer = Layer.null(name: uniqueLayerName("Null \(count)"), in: composition)
        return insertNewLayer(layer, named: "New Null Object") ? layer.id : nil
    }

    @discardableResult
    public func newAdjustmentLayer() -> UUID? {
        guard let composition else { return nil }
        let count = composition.layers.filter(\.switches.isAdjustment).count + 1
        let layer = Layer.adjustment(name: uniqueLayerName("Adjustment Layer \(count)"), in: composition)
        return insertNewLayer(layer, named: "New Adjustment Layer") ? layer.id : nil
    }

    @discardableResult
    public func newCamera() -> UUID? {
        guard let composition else { return nil }
        let count = composition.layers.filter { $0.source.camera != nil }.count + 1
        let layer = Layer.camera(name: uniqueLayerName("Camera \(count)"), in: composition)
        return insertNewLayer(layer, named: "New Camera") ? layer.id : nil
    }

    /// Adds footage and compositions as layers starting at `time` (default: the playhead), above the
    /// selection, centred — or, with `position`, centred on that composition point (a drop in the viewer).
    @discardableResult
    public func addItemsAsLayers(_ itemIDs: [UUID], at time: MediaTime? = nil, position: Vec2? = nil, index: Int? = nil) -> [UUID] {
        guard let current = composition else { return [] }
        let start = current.frameRate.floor(time ?? currentTime)
        var layers: [Layer] = []
        for id in itemIDs {
            if let asset = project.asset(id) {
                layers.append(.footage(asset, at: start, in: current))
            } else if let nested = project.composition(id), !project.nestingWouldCycle(nested: id, container: current.id) {
                layers.append(.precomp(nested, at: start, in: current))
            }
        }
        if let position {
            for i in layers.indices where layers[i].source.hasPicture {
                layers[i].transform.position.base = .vec2(position)
            }
        }
        guard !layers.isEmpty else {
            statusMessage = itemIDs.isEmpty ? nil : "A composition can't contain itself."
            return []
        }
        let at = index ?? newLayerIndex
        let name = layers.count == 1 ? (layers[0].source.compositionID != nil ? "Add Composition" : "Add Footage") : "Add \(layers.count) Layers"
        guard editComposition(name, { composition in
            for layer in layers.reversed() { composition.insertLayer(layer, at: at) }
        }) else { return [] }
        selectLayers(layers.map(\.id))
        return layers.map(\.id)
    }

    // MARK: Delete, duplicate, split

    /// Edit ▸ Clear (Delete): keyframes when keys are selected, else effects, else masks, else layers.
    public func deleteSelection() {
        if !selectedKeyframeLocators.isEmpty { removeSelectedKeyframes(); return }
        if !selectedEffects.isEmpty { removeSelectedEffects(); return }
        if !selectedMasks.isEmpty { removeSelectedMasks(); return }
        deleteLayers()
    }

    public var deleteProblem: String? {
        if !selectedKeyframeLocators.isEmpty || !selectedEffects.isEmpty || !selectedMasks.isEmpty { return nil }
        return layerProblem
    }

    public func deleteLayers() {
        let ids = editableLayerIDs
        guard !ids.isEmpty else { return }
        let time = currentTime
        if editComposition(ids.count == 1 ? "Delete Layer" : "Delete Layers", { $0.removeLayers(ids, at: time) }) {
            selection = .none
        }
    }

    /// ⌘D on layers (effects and masks duplicate when they are what's selected).
    public func duplicateSelection() {
        if !selectedEffects.isEmpty { duplicateSelectedEffects(); return }
        if !selectedMasks.isEmpty { duplicateSelectedMasks(); return }
        let ids = editableLayerIDs
        guard !ids.isEmpty else { return }
        var created: [UUID] = []
        guard editComposition(ids.count == 1 ? "Duplicate Layer" : "Duplicate Layers", { created = $0.duplicateLayers(ids) }) else { return }
        selectLayers(created)
    }

    /// ⇧⌘D: splits the selected layers (or, with none selected, every layer) at the playhead.
    public func splitLayers() {
        guard let composition else { return }
        let time = playheadFrame
        let ids = selection.layerIDs.isEmpty ? Set(composition.layers.filter { $0.isActive(at: time) && !$0.switches.isLocked }.map(\.id)) : editableLayerIDs
        var created: [UUID] = []
        guard editComposition("Split Layer", { created = $0.splitLayers(ids, at: time) }), !created.isEmpty else { return }
        selectLayers(created)
    }

    public var splitProblem: String? {
        guard let composition else { return CommandReason.noComposition }
        let time = playheadFrame
        let candidates = selection.layerIDs.isEmpty ? composition.layers.filter { !$0.switches.isLocked } : editableLayers
        if candidates.isEmpty { return selection.layerIDs.isEmpty ? CommandReason.emptyComposition : CommandReason.locked }
        return candidates.contains { $0.inPoint < time && time < $0.outPoint } ? nil : "No selected layer spans the playhead."
    }

    // MARK: Precompose

    /// ⇧⌘C. Returns the new composition's id.
    @discardableResult
    public func precompose(name: String, movingAllAttributes: Bool, openNew: Bool = false) -> UUID? {
        guard let compositionID = activeCompositionID else { return nil }
        let ids = editableLayerIDs
        guard !ids.isEmpty else { return nil }
        var nestedID: UUID?
        let moving = movingAllAttributes || ids.count > 1
        guard edit("Pre-compose", { nestedID = $0.precompose(ids, in: compositionID, name: name, movingAttributes: moving) }), let nestedID else { return nil }
        if let layer = composition?.layers.first(where: { $0.source.compositionID == nestedID }) { selectLayers([layer.id]) }
        if openNew { openComposition(nestedID, fromNestedLayer: true) }
        return nestedID
    }

    public var defaultPrecomposeName: String {
        let count = project.compositions.filter { $0.name.hasPrefix("Pre-comp") }.count + 1
        return uniqueItemName("Pre-comp \(count)")
    }

    // MARK: Parenting and mattes

    /// Parents the selected layers to `parentID` (nil unparents), keeping their place at the playhead.
    public func setParent(_ parentID: UUID?) {
        let ids = editableLayerIDs.subtracting(parentID.map { [$0] } ?? [])
        guard !ids.isEmpty else { return }
        let time = currentTime
        var ok = true
        editComposition(parentID == nil ? "Unparent" : "Set Parent") { ok = $0.setParent(parentID, of: ids, at: time, keepingPlace: true) }
        if !ok { statusMessage = "That parent would make a loop, or it is scaled to nothing." }
    }

    /// Why `parentID` can't be the selected layers' parent, or nil.
    public func parentProblem(_ parentID: UUID?) -> String? {
        if let problem = layerProblem { return problem }
        guard let parentID, let composition else { return nil }
        if editableLayerIDs == [parentID] { return "A layer can't be its own parent." }
        return editableLayerIDs.contains { composition.parentingWouldCycle(child: $0, parent: parentID) } ? "That would make a parenting loop." : nil
    }

    /// Layer ▸ Track Matte: the layer directly above each selected layer becomes its matte.
    public func setTrackMatte(_ kind: MatteKind) {
        guard let composition else { return }
        let ids = editableLayerIDs
        editComposition("Track Matte") { comp in
            for id in comp.layers.map(\.id) where ids.contains(id) {
                guard let index = composition.layerIndex(id) else { continue }
                switch kind {
                case .none:
                    comp.setMatte(nil, of: id)
                default:
                    guard index > 0 else { continue }
                    let provider = composition.layers[index - 1].id
                    comp.setMatte(TrackMatte(layerID: provider, channel: kind == .luma || kind == .lumaInverted ? .luma : .alpha,
                                             isInverted: kind == .alphaInverted || kind == .lumaInverted), of: id)
                }
            }
        }
    }

    public func trackMatteProblem(_ kind: MatteKind) -> String? {
        if let problem = layerProblem { return problem }
        guard kind != .none, let composition else { return nil }
        return editableLayers.contains { (composition.layerIndex($0.id) ?? 0) > 0 } ? nil : "The matte is the layer above: select a layer below another."
    }

    // MARK: Stacking order

    public enum StackMove: String, Sendable { case front, forward, backward, back }

    /// ⇧⌘] ⌘] ⌘[ ⇧⌘[.
    public func arrange(_ move: StackMove) {
        let ids = editableLayerIDs
        guard !ids.isEmpty, let current = composition else { return }
        let name = switch move {
        case .front: "Bring Layer to Front"
        case .forward: "Bring Layer Forward"
        case .backward: "Send Layer Backward"
        case .back: "Send Layer to Back"
        }
        editComposition(name) { comp in
            switch move {
            case .front: comp.moveLayers(ids, to: 0)
            case .back: comp.moveLayers(ids, to: current.layers.count - ids.count)
            case .forward:
                for i in comp.layers.indices.dropFirst() where ids.contains(comp.layers[i].id) && !ids.contains(comp.layers[i - 1].id) {
                    comp.layers.swapAt(i, i - 1)
                }
            case .backward:
                for i in comp.layers.indices.dropLast().reversed() where ids.contains(comp.layers[i].id) && !ids.contains(comp.layers[i + 1].id) {
                    comp.layers.swapAt(i, i + 1)
                }
            }
        }
    }

    public func arrangeProblem(_ move: StackMove) -> String? {
        if let problem = layerProblem { return problem }
        guard let composition else { return nil }
        let indices = editableLayers.compactMap { composition.layerIndex($0.id) }
        switch move {
        case .front, .forward: return indices.allSatisfy({ $0 < indices.count }) ? "The selected layers are already at the top." : nil
        case .back, .backward:
            return indices.allSatisfy({ $0 >= composition.layers.count - indices.count }) ? "The selected layers are already at the bottom." : nil
        }
    }

    // MARK: Switches, labels, names, blending

    /// Toggles a switch on the selected layers: on for all when any is off, otherwise off.
    public func toggleSwitch(_ which: LayerSwitch) {
        // Lock applies to locked layers too (to unlock them).
        let layers = which == .lock ? selectedLayers : editableLayers
        guard !layers.isEmpty else { return }
        let turnOn = layers.contains { !which.isOn($0) }
        if which == .threeD {
            let ids = Set(layers.map(\.id))
            editComposition("3D Layer") { $0.setThreeD(turnOn, of: ids) }
            return
        }
        let ids = Set(layers.map(\.id))
        editComposition(which.title) { comp in
            for i in comp.layers.indices where ids.contains(comp.layers[i].id) { which.set(turnOn, on: &comp.layers[i].switches) }
        }
    }

    public func switchProblem(_ which: LayerSwitch) -> String? {
        guard composition != nil else { return CommandReason.noComposition }
        if selectedLayers.isEmpty { return CommandReason.noLayer }
        if which == .lock { return nil }
        if editableLayers.isEmpty { return CommandReason.locked }
        if which == .threeD, editableLayers.allSatisfy({ $0.source.camera != nil }) { return "A camera is always 3D." }
        if which == .collapse, editableLayers.allSatisfy({ $0.source.compositionID == nil && $0.source.text == nil && $0.source.shape == nil }) {
            return "Only nested compositions, shapes and text collapse transformations."
        }
        return nil
    }

    /// True when every selected layer has the switch on (for a menu check mark).
    public func switchState(_ which: LayerSwitch) -> Bool {
        let layers = selectedLayers
        return !layers.isEmpty && layers.allSatisfy(which.isOn)
    }

    /// ⇧⌘L.
    public func unlockAllLayers() {
        editComposition("Unlock All Layers") { comp in
            for i in comp.layers.indices { comp.layers[i].switches.isLocked = false }
        }
    }

    public func setLabel(_ label: LabelColor) {
        editSelectedLayers("Label") { layer, _ in layer.label = label }
    }

    public func renameLayer(_ id: UUID, to name: String) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        editComposition("Rename Layer") { $0.updateLayer(id) { $0.name = trimmed } }
    }

    public func setBlendMode(_ mode: BlendMode) {
        editSelectedLayers("Blending Mode") { layer, _ in layer.blendMode = mode }
    }

    /// ⇧= and ⇧-: the next or previous blending mode of the lead layer, for every selected layer.
    public func cycleBlendMode(by step: Int) {
        guard let lead = editableLayers.first else { return }
        let all = BlendMode.allCases
        let index = all.firstIndex(of: lead.blendMode) ?? 0
        setBlendMode(all[(index + step + all.count) % all.count])
    }

    // MARK: Time

    /// Time Stretch to `stretch` percent, holding `pivot` in place.
    func timeStretch(to stretch: Double, holding pivot: StretchPivot) {
        guard stretch.isFinite, stretch != 0 else { return }
        let layers = editableLayers
        guard !layers.isEmpty else { return }
        editComposition("Time Stretch") { comp in
            for layer in layers {
                let factor = stretch / layer.stretch
                comp.timeStretch([layer.id], factor: factor, holding: pivot)
            }
        }
    }

    public func reverseLayers() {
        let ids = editableLayerIDs
        editComposition("Time-Reverse Layer") { composition in
            // Core runs a reversed layer's source backward through time remapping. Layers with no
            // source clock (solids, shapes, text, nulls) only have keyframes to reverse: don't leave
            // a Time Remap property on them.
            let unclocked = Set(composition.layers.filter { ids.contains($0.id) && !$0.hasAudioProperties && !$0.isTimeRemapEnabled }.map(\.id))
            composition.reverseLayers(ids)
            for id in unclocked {
                composition.updateLayer(id) {
                    $0.isTimeRemapEnabled = false
                    $0.timeRemap = .number(0)
                }
            }
        }
    }

    public func toggleTimeRemap() {
        let layers = editableLayers.filter { $0.source.assetID != nil || $0.source.compositionID != nil }
        guard !layers.isEmpty else { return }
        let enable = layers.contains { !$0.isTimeRemapEnabled }
        editComposition(enable ? "Enable Time Remapping" : "Disable Time Remapping") { comp in
            for layer in layers { comp.enableTimeRemap(enable, of: layer.id) }
        }
    }

    public var timeProblem: String? {
        if let problem = layerProblem { return problem }
        return editableLayers.contains { $0.source.assetID != nil || $0.source.compositionID != nil } ? nil
            : "Time remapping works on footage and nested compositions."
    }

    public func freezeFrame() {
        let layers = editableLayers.filter { $0.source.assetID != nil || $0.source.compositionID != nil }
        let time = playheadFrame
        editComposition("Freeze Frame") { comp in
            for layer in layers { comp.freezeFrame(layer.id, at: time) }
        }
    }

    /// `[` / `]` move the layers' in or out points to the playhead; ⌥`[` / ⌥`]` trim them there.
    public func moveEdge(toPlayhead edge: LayerEdge, trimming: Bool) {
        var ids = editableLayerIDs
        let time = playheadFrame
        let end = time + (composition?.frameRate.frameDuration ?? .zero)
        if trimming, let composition {
            // Trimming to a playhead that is outside the layer would leave a one-frame sliver: leave
            // such layers as they are.
            ids = ids.filter { id in
                guard let layer = composition.layer(id) else { return false }
                return edge == .in ? time < layer.outPoint : end > layer.inPoint
            }
        }
        guard !ids.isEmpty else { return }
        let name = trimming ? (edge == .in ? "Trim In Point" : "Trim Out Point") : (edge == .in ? "Move In Point" : "Move Out Point")
        switch edge {
        // ] moves the layer so it ends at the end of the frame under the playhead, as After Effects does.
        case .in: editComposition(name) { $0.setInPoint(time, of: ids, trimming: trimming) }
        case .out: editComposition(name) { $0.setOutPoint(end, of: ids, trimming: trimming) }
        }
    }

    public enum LayerEdge: String, Sendable { case `in`, out }

    /// Animation ▸ Keyframe Assistant ▸ Sequence Layers: in stack order, each layer starting as the one
    /// above it ends, overlapping by `overlap`.
    public func sequenceLayers(overlap: MediaTime) {
        let ids = editableLayers.map(\.id)
        guard ids.count > 1 else { return }
        editComposition("Sequence Layers") { $0.sequenceLayers(ids, overlap: overlap) }
    }

    // MARK: Transform

    /// Layer ▸ Transform ▸ Reset: the transform a new layer of this kind gets.
    public func resetTransform() {
        editSelectedLayers("Reset Transform") { layer, composition in
            let fresh = self.freshTransform(for: layer, in: composition)
            layer.transform = fresh
            if layer.switches.is3D {
                layer.switches.is3D = false
                var comp = Composition(size: composition.size)
                comp.layers = [layer]
                comp.setThreeD(true, of: [layer.id])
                layer = comp.layers[0]
            }
        }
    }

    func freshTransform(for layer: Layer, in composition: Composition) -> LayerTransform {
        let center = Vec2(Double(composition.size.width) / 2, Double(composition.size.height) / 2)
        switch layer.source {
        case .text, .shape, .null, .camera:
            return LayerTransform(position: center)
        default:
            let size = project.sourceSize(of: layer, in: composition)
            return LayerTransform(anchor: Vec2(Double(size.width) / 2, Double(size.height) / 2), position: center)
        }
    }

    /// ⌥⌘Home: moves each layer's anchor point to the centre of its content without moving its picture.
    public func centerAnchorPoint() {
        guard let compositionID = activeCompositionID else { return }
        let time = currentTime
        let evaluator = preview.evaluator
        editSelectedLayers("Center Anchor Point in Layer Content") { layer, _ in
            let bounds = evaluator.contentBounds(of: layer.id, in: compositionID, at: time)
            guard !bounds.isEmpty, layer.source.camera == nil else { return }
            let a = layer.layerTime(at: time)
            let oldAnchor = layer.transform.anchorPoint.value(at: a).vec3 ?? .zero
            let newAnchor = Vec3(bounds.center.x, bounds.center.y, oldAnchor.z)
            let local = layer.transform.matrix(at: a, is3D: layer.switches.is3D)
            let moved = local.apply(newAnchor) - local.apply(oldAnchor)
            let delta = newAnchor - oldAnchor
            layer.transform.anchorPoint.mapValues { value in
                guard let v = value.vec3 else { return value }
                return value.kind == .vec3 ? .vec3(v + delta) : .vec2(Vec2(v.x + delta.x, v.y + delta.y))
            }
            // Position's whole animation moves with the anchor, joined or separated alike.
            layer.transform.translatePosition(by: layer.switches.is3D ? moved : Vec3(moved.x, moved.y, 0))
        }
    }

    /// ⌥⌘F, ⌥⇧⌘H, ⌥⇧⌘G: scales and centres each layer so its content fills the composition (both
    /// ways), its width or its height. Rotation goes to zero.
    public func fitToComposition(_ mode: FitMode) {
        guard let compositionID = activeCompositionID else { return }
        let time = currentTime
        let evaluator = preview.evaluator
        let name = switch mode {
        case .both: "Fit to Comp"
        case .width: "Fit to Comp Width"
        case .height: "Fit to Comp Height"
        }
        editSelectedLayers(name) { layer, composition in
            let bounds = evaluator.contentBounds(of: layer.id, in: compositionID, at: time)
            guard !bounds.isEmpty, layer.source.camera == nil else { return }
            let sx = Double(composition.size.width) / bounds.width, sy = Double(composition.size.height) / bounds.height
            let scale: Vec2 = switch mode {
            case .both: Vec2(sx, sy)
            case .width: Vec2(sx, sx)
            case .height: Vec2(sy, sy)
            }
            let a = layer.layerTime(at: time)
            let anchor = layer.transform.anchorPoint.value(at: a).vec2 ?? .zero
            let center = Vec2(Double(composition.size.width) / 2, Double(composition.size.height) / 2)
            var target = Vec2(center.x + scale.x * (anchor.x - bounds.center.x), center.y + scale.y * (anchor.y - bounds.center.y))
            var parentScale = Vec2(1, 1)
            if let parent = layer.parentID {
                let world = evaluator.worldMatrix(of: parent, in: compositionID, at: time)
                if world.isInvertible {
                    target = world.inverse.apply(target)
                    let m = world.affine2D
                    parentScale = Vec2(max(hypot(m.a, m.b), 1e-9), max(hypot(m.c, m.d), 1e-9))
                }
            }
            let percent = Vec2(scale.x * 100 / parentScale.x, scale.y * 100 / parentScale.y)
            Self.setValue(on: &layer, .scale, layer.switches.is3D ? .vec3(Vec3(percent.x, percent.y, 100)) : .vec2(percent), at: a)
            Self.setValue(on: &layer, .position, layer.switches.is3D ? .vec3(Vec3(target.x, target.y, layer.transform.positionValue(at: a).vec3?.z ?? 0)) : .vec2(target), at: a)
            Self.setValue(on: &layer, .rotation, .number(0), at: a)
        }
    }

    /// Flips the selected layers by negating their horizontal or vertical scale.
    public func flip(horizontal: Bool) {
        let time = currentTime
        editSelectedLayers(horizontal ? "Flip Horizontal" : "Flip Vertical") { layer, _ in
            let a = layer.layerTime(at: time)
            guard let s = layer.transform.scale.value(at: a).vec3 else { return }
            let flipped = horizontal ? Vec3(-s.x, s.y, s.z) : Vec3(s.x, -s.y, s.z)
            Self.setValue(on: &layer, .scale, layer.switches.is3D ? .vec3(flipped) : .vec2(Vec2(flipped.x, flipped.y)), at: a)
        }
    }

    /// Sets a property at layer time `a` (a keyframe when animated). `transform/position` sets Position
    /// joined or separated alike (separated, only the dimensions that change).
    static func setValue(on layer: inout Layer, _ path: PropertyPath, _ value: PropertyValue, at a: MediaTime) {
        if path == .position && layer.isPositionSeparated {
            guard value.kind == layer.transform.position.base.kind else { return }
            layer.transform.setPositionValue(value, at: a)
            return
        }
        layer.updateProperty(at: path) { property in
            guard property.kind == value.kind else { return }
            property.setValue(value, at: a)
        }
    }

    // MARK: Align and distribute

    /// The Align panel: lines up the selected layers' edges or centres with the selection's bounds or
    /// the composition's.
    public func align(_ edge: AlignEdge, to target: AlignTarget) {
        let layers = editableLayers
        guard let composition else { return }
        let bounds = layers.compactMap { layer in worldBounds(of: layer.id).map { (layer.id, $0) } }
        guard !bounds.isEmpty else { return }
        let reference: Rect = target == .composition || bounds.count == 1
            ? Rect(x: 0, y: 0, width: Double(composition.size.width), height: Double(composition.size.height))
            : bounds.dropFirst().reduce(bounds[0].1) { $0.union($1.1) }
        let goal = edge.coordinate(of: reference)
        var deltas: [UUID: Vec2] = [:]
        for (id, rect) in bounds {
            let d = goal - edge.coordinate(of: rect)
            deltas[id] = edge.isHorizontal ? Vec2(d, 0) : Vec2(0, d)
        }
        moveLayers(by: deltas, named: "Align Layers")
    }

    /// Distributes three or more layers so their edges or centres are evenly spaced between the outermost two.
    public func distribute(_ edge: AlignEdge) {
        let bounds = editableLayers.compactMap { layer in worldBounds(of: layer.id).map { (id: layer.id, rect: $0) } }
        guard bounds.count >= 3 else { return }
        let sorted = bounds.sorted { edge.coordinate(of: $0.rect) < edge.coordinate(of: $1.rect) }
        let first = edge.coordinate(of: sorted[0].rect), last = edge.coordinate(of: sorted[sorted.count - 1].rect)
        let step = (last - first) / Double(sorted.count - 1)
        var deltas: [UUID: Vec2] = [:]
        for (i, entry) in sorted.enumerated() {
            let d = first + step * Double(i) - edge.coordinate(of: entry.rect)
            deltas[entry.id] = edge.isHorizontal ? Vec2(d, 0) : Vec2(0, d)
        }
        moveLayers(by: deltas, named: "Distribute Layers")
    }

    public func alignProblem(distribute: Bool) -> String? {
        if let problem = layerProblem { return problem }
        if distribute, editableLayers.count < 3 { return "Select three or more layers to distribute." }
        return nil
    }

    /// Moves layers by composition-space offsets (converted into each parent's space), at the playhead.
    func moveLayers(by deltas: [UUID: Vec2], named name: String) {
        guard let compositionID = activeCompositionID else { return }
        let time = currentTime
        let evaluator = preview.evaluator
        editComposition(name) { comp in
            for (id, delta) in deltas where delta != .zero {
                guard let index = comp.layerIndex(id) else { continue }
                var layer = comp.layers[index]
                var local = delta
                if let parent = layer.parentID {
                    let world = evaluator.worldMatrix(of: parent, in: compositionID, at: time)
                    guard world.isInvertible else { continue }
                    let inverse = world.inverse
                    local = inverse.apply(delta) - inverse.apply(Vec2.zero)
                }
                let a = layer.layerTime(at: time)
                guard let p = layer.transform.positionValue(at: a).vec3 else { continue }
                let moved = Vec3(p.x + local.x, p.y + local.y, p.z)
                Self.setValue(on: &layer, .position, layer.switches.is3D ? .vec3(moved) : .vec2(Vec2(moved.x, moved.y)), at: a)
                comp.layers[index] = layer
            }
        }
    }

    // MARK: Selection

    public func selectAllLayers() {
        guard let composition else { return }
        selectLayers(composition.layers.filter { !(composition.hidesShyLayers && $0.switches.isShy) }.map(\.id))
    }

    public func deselectAll() {
        if !selection.isEmpty { selection = .none }
    }

    public func invertLayerSelection() {
        guard let composition else { return }
        selectLayers(composition.layers.map(\.id).filter { !selection.layerIDs.contains($0) })
    }

    /// Select Label Group: every layer with a label of the selected layers (or `label`).
    public func selectLabelGroup(_ label: LabelColor? = nil) {
        guard let composition else { return }
        let labels = label.map { [$0] } ?? Set(selectedLayers.map(\.label))
        selectLayers(composition.layers.filter { labels.contains($0.label) }.map(\.id))
    }

    /// ⌘↓ / ⌘↑: selects the layer below or above the selection (wrapping).
    public func selectAdjacentLayer(below: Bool) {
        guard let composition, !composition.layers.isEmpty else { return }
        let indices = selectedLayers.compactMap { composition.layerIndex($0.id) }
        let count = composition.layers.count
        let next: Int = if let edge = below ? indices.max() : indices.min() {
            (edge + (below ? 1 : -1) + count) % count
        } else {
            below ? 0 : count - 1
        }
        selectLayers([composition.layers[next].id])
    }

    // MARK: Markers

    /// Adds a marker at the playhead: on each selected layer (in its layer time), or on the
    /// composition when no layer is selected.
    public func addMarker(comment: String = "") {
        let time = playheadFrame
        if editableLayers.isEmpty {
            editComposition("Add Marker") { $0.markers.append(Marker(time: time, comment: comment)); $0.markers.sort { $0.time < $1.time } }
        } else {
            editSelectedLayers("Add Marker") { layer, _ in
                layer.markers.append(Marker(time: layer.layerTime(at: time), comment: comment))
                layer.markers.sort { $0.time < $1.time }
            }
        }
    }

    /// Removes the selected layers' markers, or the composition's with no layer selected.
    public func removeAllMarkers() {
        if editableLayers.isEmpty {
            editComposition("Delete All Markers") { $0.markers.removeAll() }
        } else {
            editSelectedLayers("Delete All Markers") { layer, _ in layer.markers.removeAll() }
        }
    }

    public func updateMarker(_ id: UUID, comment: String, duration: MediaTime, label: LabelColor) {
        editComposition("Edit Marker") { comp in
            if let index = comp.markers.firstIndex(where: { $0.id == id }) {
                comp.markers[index].comment = comment
                comp.markers[index].duration = duration
                comp.markers[index].label = label
                return
            }
            for l in comp.layers.indices {
                if let index = comp.layers[l].markers.firstIndex(where: { $0.id == id }) {
                    comp.layers[l].markers[index].comment = comment
                    comp.layers[l].markers[index].duration = duration
                    comp.layers[l].markers[index].label = label
                }
            }
        }
    }
}
