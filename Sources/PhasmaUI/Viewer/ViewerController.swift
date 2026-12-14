// OWNER: Viewer workstream. The viewer's tools: what a click, a drag, a key or a scroll does with each
// tool, independent of any window, so tests drive it with synthetic events against a headless session.
// The overlay view forwards AppKit events here; this calls back for redraws.
//
// Every drag follows the session's rule: `beginInteractiveEdit` once the pointer has moved, the drag's
// total change applied to that starting composition on every move (`previewInteractiveEdit`), then
// `commitInteractiveEdit` (one undo step) — or `cancelInteractiveEdit` on Escape.
import AppKit
import PhasmaCore
import PhasmaEval
import PhasmaVector
import simd

/// A pointer event in the overlay's coordinates (points, y down).
struct PointerEvent {
    var location: CGPoint
    var modifiers: NSEvent.ModifierFlags = []
    var clickCount = 1

    var shift: Bool { modifiers.contains(.shift) }
    var option: Bool { modifiers.contains(.option) }
    var command: Bool { modifiers.contains(.command) }
}

@MainActor
final class ViewerController {
    let session: EditorSession
    /// The current composition ↔ view mapping (the overlay supplies it from the picture's place).
    var mappingProvider: () -> ViewMapping = { ViewMapping(origin: .zero, scale: 1) }
    /// Size of the overlay, in points (for scroll and zoom about the centre).
    var viewSize: () -> CGSize = { .zero }
    var backingScale: () -> CGFloat = { 2 }
    /// Asks the host to redraw with a new scene.
    var onSceneChange: ((OverlayScene) -> Void)?
    /// Asks the host to change the viewport (zoom tool, hand tool, scroll).
    var onViewportChange: ((Viewport) -> Void)?
    var viewport = Viewport()
    /// Text editing wants the input view to become first responder (true) or to give it up.
    var onTextEditingChange: ((Bool) -> Void)?
    /// A click landed in the text being edited (its characters or its box handles): the text's input
    /// view should have the keys again (focus may have gone to the Character panel meanwhile).
    var onTextNeedsFocus: (() -> Void)?

    private(set) var scene = OverlayScene()
    let boundsCache = ContentBoundsCache()
    /// The layer an effect or preset being dragged over the viewer would apply to (its corners).
    var dropOutline: [Vec2]?
    private var motionPathCache: [UUID: (key: MotionPathKey, path: MotionPath?)] = [:]

    // MARK: Editing state

    /// Vertices selected on mask and shape paths.
    var selectedVertices: Set<VertexRef> = [] { didSet { refresh() } }
    /// Keyframes selected on motion paths.
    var selectedMotionKeys: Set<KeyframeLocator> = [] { didSet { refresh() } }
    private(set) var penDraft: PenDraft?
    private(set) var text: TextEditController?
    /// The tool that was chosen when editing began: choosing another one commits the text.
    private var textTool: Tool?
    var caretVisible = true
    private var snapLines: [SnapLine] = []
    private var gesture: Gesture?
    private var lastClick: (point: CGPoint, layer: UUID?)?
    /// Space held: the Hand tool, whatever the tool is.
    var isSpaceHeld = false
    /// Shape draft modifiers changed by arrow keys while dragging.
    private var draftAdjust: (roundness: Double?, points: Int?) = (nil, nil)

    init(session: EditorSession) {
        self.session = session
    }

    var state: ViewerState { session.viewerState }
    var mapping: ViewMapping { mappingProvider() }
    var time: MediaTime { session.currentTime }
    var evaluator: Evaluator { session.preview.evaluator }

    /// Pointer tolerance in composition pixels.
    var slop: Double { mapping.pixels(Theme.Viewer.hitSlop) }

    var effectiveTool: Tool {
        if isSpaceHeld { return .hand }
        return session.tool
    }

    // MARK: Gestures

    private enum Gesture {
        /// Waiting to see whether a press becomes a drag.
        case press(start: CGPoint, then: Pending)
        case transform(TransformDrag, snap: SnapContext?)
        case marquee(start: Vec2, current: Vec2, additive: Bool, base: Set<UUID>)
        case motionKey(KeyframeLocator, parentWorld: Affine2, start: Vec2, base: Composition)
        case motionTangent(KeyframeLocator, outgoing: Bool, parentWorld: Affine2, base: Composition)
        case vertices(Set<VertexRef>, paths: [EditablePath], start: Vec2, base: Composition, snap: SnapTargets?)
        case pathTangent(VertexRef, outgoing: Bool, paths: [EditablePath], base: Composition)
        case freeTransform(FreeTransformDrag)
        case pen(draggingVertex: Int, start: Vec2)
        case shape(ShapeDraft, target: ShapeToolTarget, toTarget: Affine2, base: Composition, ids: (UUID, UUID))
        case pan(start: CGPoint, viewport: Viewport)
        /// A box text's resize handle dragged: the layer's pose and position when it began, and where
        /// the press was in its plane (layer pixels).
        case textBox(TextBoxHandle, start: Vec2, size: Vec2, pose: LayerPose, position: (Vec2, Double?))
        /// The Zoom tool dragged: a rectangle (composition pixels) to fill the view with.
        case zoomMarquee(start: Vec2, current: Vec2, zoomOut: Bool)
        case textSelect(granularity: Int, anchor: Range<Int>)
        case newText(start: Vec2)
        case guide(id: UUID, axis: ViewerGuide.Axis, isNew: Bool, base: Composition)
        /// The tracker's region moved (no handle) or resized from a handle, measured in the tracked
        /// layer's plane as the drag began.
        case trackRegion(TextBoxHandle?, start: Vec2, region: Rect, pose: LayerPose)
        case effectPoint(layerID: UUID, path: PropertyPath, world: Affine2, base: Composition)
    }

    /// What a press turns into once it moves (or what a click does if it doesn't).
    private enum Pending {
        /// `clickedLayer`: a click without a drag reaches the layer beneath it. `deselects`: a ⇧-click
        /// without a drag takes the layer out of the selection.
        case move(layer: UUID, handle: TransformHandle, clickedLayer: UUID?, deselects: Bool = false)
        case rotate(layer: UUID)
        case anchor(layer: UUID)
        case marquee(additive: Bool)
        case vertices(Set<VertexRef>)
    }

    private struct SnapContext {
        var targets: SnapTargets
        var box: Rect
        var points: [Vec2]
    }

    struct FreeTransformDrag {
        var refs: Set<VertexRef>
        var paths: [EditablePath]
        var base: Composition
        var box: Rect
        var handle: TransformHandle
        var start: Vec2
    }

    /// The free-transform box shown after double-clicking a path: its vertices and their box.
    private(set) var freeTransform: (refs: Set<VertexRef>, box: Rect)?

    var isDragging: Bool {
        if case .press = gesture { return false }
        return gesture != nil
    }

    // MARK: Poses

    private func composition() -> Composition? { session.composition }

    func poses(for ids: Set<UUID>, in composition: Composition) -> [UUID: LayerPose] {
        var result: [UUID: LayerPose] = [:]
        let evaluator = self.evaluator
        for layer in composition.layers where ids.contains(layer.id) {
            result[layer.id] = LayerGeometry.pose(of: layer, in: composition, evaluator: evaluator, at: time, cache: boundsCache)
        }
        return result
    }

    /// The selected layers' poses, top first, that show handles (in range, not cameras).
    func selectedPoses() -> [LayerPose] {
        guard let composition = composition() else { return [] }
        let selected = session.selection.layerIDs
        let all = poses(for: selected, in: composition)
        return composition.layers.compactMap { all[$0.id] }.filter { $0.isActive && $0.kind != .camera }
    }

    func editablePaths() -> [EditablePath] {
        guard state.showsPaths, state.showsLayerControls, let composition = composition() else { return [] }
        let selected = session.selection.layerIDs
        let evaluator = self.evaluator
        return composition.layers.filter { selected.contains($0.id) && $0.isActive(at: time) }.flatMap { layer in
            let world = Affine2(evaluator.worldMatrix(of: layer.id, in: composition.id, at: time))
            return PathEditing.paths(of: layer, in: composition, evaluator: evaluator, at: time, world: world)
        }
    }

    // MARK: Hit-testing the selection's handles

    func handle(at p: Vec2, poses: [LayerPose]) -> (UUID, TransformHandle)? {
        let m = mapping
        let reach = Theme.Viewer.hitSlop
        // The anchor isn't a handle of the Selection tool (dragging it moves the layer, as in After
        // Effects); the Anchor Point tool moves it. Handles are where they are drawn: through each
        // layer's projection.
        for pose in poses where !pose.isLocked {
            for (handle, point) in LayerGeometry.handles(of: pose) where m.view(point).distance(to: m.view(p)) <= reach {
                return (pose.id, handle)
            }
        }
        // Just outside a corner: rotate.
        for pose in poses where !pose.isLocked && !pose.bounds.isEmpty && !pose.contains(p) {
            for (handle, point) in LayerGeometry.handles(of: pose) {
                guard case .corner(let i) = handle else { continue }
                if m.view(point).distance(to: m.view(p)) <= Theme.Viewer.rotateReach { return (pose.id, .rotate(i)) }
            }
        }
        return nil
    }

    // MARK: Mouse

    func mouseDown(_ e: PointerEvent) {
        guard let composition = composition() else { return }
        let p = mapping.composition(e.location)

        if let pick = state.pointPick, let layer = composition.layer(pick.layerID) {
            let world = Affine2(evaluator.worldMatrix(of: layer.id, in: composition.id, at: time))
            let local = world.inverse.apply(p)
            state.pointPick = nil
            pick.picker?.viewer(didPick: local, inLayer: layer.id)
            return
        }

        if let guideHit = guide(at: e.location), !state.locksGuides, state.showsGuides, effectiveTool != .hand,
           let base = session.beginInteractiveEdit() {
            gesture = .guide(id: guideHit.id, axis: guideHit.axis, isNew: false, base: base)
            return
        }

        if effectiveTool != .hand, let hit = trackRegionHit(p, composition: composition) {
            gesture = .trackRegion(hit.handle, start: hit.start, region: hit.region, pose: hit.pose)
            return
        }

        switch effectiveTool {
        case .hand:
            gesture = .pan(start: e.location, viewport: viewport)
        case .zoom:
            // A click steps (⌥ out); a drag frames the rectangle drawn.
            gesture = .zoomMarquee(start: p, current: p, zoomOut: e.option)
        case .text:
            textMouseDown(e, p: p, composition: composition)
        case .pen:
            penMouseDown(e, p: p, composition: composition)
        case .rectangle, .roundedRectangle, .ellipse, .polygon, .star:
            endTextEditing(commit: true)
            shapeMouseDown(e, p: p, composition: composition)
        case .selection, .rotate, .anchorPoint:
            if let text, textHit(p, editing: text) {
                textMouseDown(e, p: p, composition: composition)
                return
            }
            endTextEditing(commit: true)
            selectionMouseDown(e, p: p, composition: composition)
        }
    }

    func mouseDragged(_ e: PointerEvent) {
        guard let gesture else { return }
        let p = mapping.composition(e.location)
        switch gesture {
        case .press(let start, let pending):
            guard start.distance(to: e.location) >= 3 else { return }
            beginDrag(pending, from: mapping.composition(start))
            mouseDragged(e)
        case .transform(var drag, let snap):
            previewTransform(&drag, snap: snap, pointer: p, e: e)
            self.gesture = .transform(drag, snap: snap)
        case .marquee(let start, _, let additive, let base):
            self.gesture = .marquee(start: start, current: p, additive: additive, base: base)
            applyMarquee(Rect(from: start, to: p), additive: additive, base: base)
        case .motionKey(let key, let parentWorld, let start, let base):
            preview(MotionPaths.moveKey(key, by: p - start, in: base, parentWorld: parentWorld))
        case .motionTangent(let key, let outgoing, let parentWorld, let base):
            preview(MotionPaths.dragTangent(key, outgoing: outgoing, to: p, broken: e.option, in: base, parentWorld: parentWorld))
        case .vertices(let refs, let paths, let start, let base, let targets):
            var delta = p - start
            if e.shift { delta = TransformDrag.constrained(delta) }
            snapLines = []
            if let targets, snapsNow(e) {
                let points = PathEditing.points(of: refs, paths: paths)
                let r = Snapping.snapMove(box: Rect(enclosing: points), points: [], delta: delta, targets: targets,
                                          threshold: mapping.pixels(Theme.Viewer.snapDistance))
                delta += r.offset
                snapLines = r.lines
            }
            preview(PathEditing.moveVertices(refs, by: delta, in: base, paths: paths, at: time))
        case .pathTangent(let ref, let outgoing, let paths, let base):
            preview(PathEditing.dragTangent(ref, outgoing: outgoing, to: p, broken: e.option, in: base, paths: paths, at: time))
        case .freeTransform(let drag):
            preview(freeTransformed(drag, pointer: p, e: e))
        case .pen(let index, _):
            guard var draft = penDraft else { return }
            draft.dragTangent(of: index, to: draft.toComposition.inverse.apply(p), broken: e.option)
            penDraft = draft
            refresh()
        case .shape(var draft, let target, let toTarget, let base, let ids):
            draft.current = toTarget.apply(p)
            draft.constrained = e.shift
            draft.fromCentre = e.option || draft.kind.isPolystar
            if let r = draftAdjust.roundness { draft.roundness = r }
            if let n = draftAdjust.points { draft.points = n }
            self.gesture = .shape(draft, target: target, toTarget: toTarget, base: base, ids: ids)
            if let made = ShapeTools.apply(draft, target: target, to: base, fill: state.shapeFill, stroke: state.shapeStroke,
                                           strokeWidth: state.shapeStrokeWidth, ids: ids) {
                preview(made.composition)
            } else {
                preview(base)
            }
        case .zoomMarquee(let start, _, let zoomOut):
            self.gesture = .zoomMarquee(start: start, current: p, zoomOut: zoomOut)
            refresh()
        case .textBox(let handle, let start, let size, let pose, let position):
            // Measured in the layer's plane as it was when the drag began (moving the top or left edge
            // moves the layer, which mustn't feed back into the measurement).
            guard let here = pose.layerPoint(p), let text else { return }
            let minimum = max(text.document.style.fontSize, 8)
            let (origin, next) = handle.resized(size: size, by: here - start, minimum: minimum)
            if var composition = composition() {
                // The layer moves by the box's top-left, so the edges not taken stay where they are.
                let shift: Vec3
                if pose.is3D {
                    let v = pose.localMatrix.simd * SIMD4(origin.x, origin.y, 0, 0)
                    shift = Vec3(v.x, v.y, v.z)
                } else {
                    let v = pose.local.applyVector(origin)
                    shift = Vec3(v.x, v.y, 0)
                }
                TransformDrag.write(position.0 + Vec2(shift.x, shift.y), z: position.1.map { $0 + shift.z }, .position, text.layerID,
                                    in: &composition, at: time)
                session.previewInteractiveEdit(composition)
            }
            text.update { document, _ in document.boxSize = next }
            refresh()
        case .pan(let start, let viewport):
            var v = viewport
            v.pan(by: CGPoint(x: e.location.x - start.x, y: e.location.y - start.y), viewSize: viewSize(),
                  compositionSize: composition()?.size ?? .hd1080, backingScale: backingScale())
            setViewport(v)
        case .textSelect(let granularity, let anchor):
            guard let text else { return }
            let i = textIndex(at: p, text)
            let unit: Range<Int> = granularity == 2 ? text.wordRange(at: i) : (granularity >= 3 ? text.lineRange(at: i) : i..<i)
            let lo = min(anchor.lowerBound, unit.lowerBound), hi = max(anchor.upperBound, unit.upperBound)
            if unit.lowerBound < anchor.lowerBound { text.setSelection(anchor: hi, head: lo) } else { text.setSelection(anchor: lo, head: hi) }
        case .newText:
            refresh()
        case .guide(let id, let axis, _, let base):
            moveGuide(id, axis: axis, base: base, to: p)
        case .trackRegion(let handle, let start, let region, let pose):
            guard let here = pose.layerPoint(p) else { return }
            let delta = here - start
            var next = region
            if let handle {
                let (origin, size) = handle.resized(size: Vec2(region.width, region.height), by: delta, minimum: 4)
                next = Rect(x: region.x + origin.x, y: region.y + origin.y, width: size.x, height: size.y)
            } else {
                next.x += delta.x
                next.y += delta.y
            }
            if session.tracking.region != next { session.tracking.region = next }
            refresh()
        case .effectPoint(let layerID, let path, let world, let base):
            var edited = base
            edited.setValue(.vec2(world.inverse.apply(p)), of: path, layer: layerID, at: time)
            preview(edited)
        }
    }

    func mouseUp(_ e: PointerEvent) {
        guard let gesture else { return }
        self.gesture = nil
        let p = mapping.composition(e.location)
        snapLines = []
        switch gesture {
        case .press(_, let pending):
            click(pending, e: e, p: p)
        case .transform(let drag, _):
            let name: String = switch drag.handle {
            case .body: "Move"
            case .anchor: "Move Anchor Point"
            case .rotate: "Rotate"
            case .corner, .edge: "Scale"
            }
            commit(name)
        case .marquee:
            break
        case .motionKey:
            commit("Move Keyframe")
        case .motionTangent:
            commit("Change Spatial Tangents")
        case .vertices:
            commit("Move Vertices")
        case .pathTangent:
            commit("Change Tangents")
        case .freeTransform:
            commit("Free Transform Points")
        case .pen:
            if let draft = penDraft, draft.isClosed { finishPen() }
        case .shape(_, let target, _, _, let ids):
            let name: String = if case .mask = target { "New Mask" } else { "New Shape" }
            commit(name)
            var selection = session.selection
            switch target {
            case .mask(let layerID):
                selection.layerIDs = [layerID]
                selection.maskIDs = [ids.1]
            case .shapeGroup(let layerID):
                selection.layerIDs = [layerID]
                selection.shapeItemIDs = [ids.1]
            case .newShapeLayer:
                if composition()?.layer(ids.0) != nil { selection = Selection(); selection.layerIDs = [ids.0] }
            }
            session.selection = selection
        case .textBox:
            break
        case .pan:
            break
        case .zoomMarquee(let start, _, let zoomOut):
            let a = mapping.view(start), b = e.location
            if a.distance(to: b) < 4 { zoom(by: zoomOut ? -1 : 1, about: b) } else { zoom(toFrame: CGRect(x: min(a.x, b.x), y: min(a.y, b.y), width: abs(b.x - a.x), height: abs(b.y - a.y))) }
        case .textSelect:
            break
        case .newText(let start):
            let boxed = simd_length(p - start) >= mapping.pixels(6)
            beginNewText(at: start, box: boxed ? Rect(from: start, to: p) : nil)
        case .guide(let id, _, let isNew, let base):
            // Dropped back over the ruler (outside the view): the guide goes.
            if !CGRect(origin: .zero, size: viewSize()).contains(e.location) {
                if isNew {
                    session.cancelInteractiveEdit()
                } else {
                    var removed = base
                    removed.guides.removeAll { $0.id == id }
                    session.previewInteractiveEdit(removed)
                    commit("Remove Guide")
                }
            } else {
                commit(isNew ? "Add Guide" : "Move Guide")
            }
        case .effectPoint:
            commit("Change Point")
        case .trackRegion:
            break
        }
        refresh()
    }

    /// Escape: cancels a drag in progress (everything goes back), or finishes the pen's path, or
    /// cancels picking a point. Returns false when there was nothing to cancel.
    @discardableResult
    func cancel() -> Bool {
        if let gesture {
            self.gesture = nil
            snapLines = []
            switch gesture {
            case .press, .pan, .textSelect, .newText, .zoomMarquee, .textBox: break
            case .trackRegion(_, _, let region, _):
                session.tracking.region = region
            case .marquee(_, _, _, let base):
                var s = session.selection
                s.layerIDs = base
                session.selection = s
            default:
                session.cancelInteractiveEdit()
            }
            refresh()
            return true
        }
        if penDraft != nil { finishPen(); return true }
        if state.pointPick != nil { state.cancelPickingPoint(); return true }
        if freeTransform != nil { freeTransform = nil; refresh(); return true }
        return false
    }

    // MARK: Selection tool

    private func selectionMouseDown(_ e: PointerEvent, p: Vec2, composition: Composition) {
        let selectedPoses = selectedPoses()
        let showsControls = state.showsLayerControls

        // A free-transform box around path points takes the press first.
        if let ft = freeTransform, let hit = freeTransformHandle(at: p, box: ft.box) {
            guard let base = session.beginInteractiveEdit() else { return }
            gesture = .freeTransform(FreeTransformDrag(refs: ft.refs, paths: editablePaths(), base: base, box: ft.box, handle: hit, start: p))
            return
        }
        freeTransform = nil

        if effectiveTool == .rotate {
            // Anywhere: rotate the selection (a click on an unselected layer selects it first).
            if let target = LayerGeometry.clickTarget(at: p, current: [], cycling: false, in: composition, evaluator: evaluator, at: time,
                                                      cache: boundsCache), !session.selection.layerIDs.contains(target) {
                select([target], additive: e.shift)
            }
            guard let primary = TransformDrag.topLevel(session.selection.layerIDs, in: composition).first else { return }
            gesture = .press(start: e.location, then: .rotate(layer: primary))
            return
        }
        if effectiveTool == .anchorPoint {
            if let target = LayerGeometry.clickTarget(at: p, current: [], cycling: false, in: composition, evaluator: evaluator, at: time,
                                                      cache: boundsCache), !session.selection.layerIDs.contains(target) {
                select([target], additive: e.shift)
            }
            guard let primary = TransformDrag.topLevel(session.selection.layerIDs, in: composition).first else { return }
            gesture = .press(start: e.location, then: .anchor(layer: primary))
            return
        }

        if showsControls {
            // Effect points of selected effects.
            if let hit = effectPointHit(p, composition: composition) {
                guard let base = session.beginInteractiveEdit() else { return }
                gesture = .effectPoint(layerID: hit.layerID, path: hit.path, world: hit.world, base: base)
                return
            }
            // Motion-path keys and tangents.
            if let hit = motionHit(p) {
                if e.command, case .key(let key, _) = hit {
                    session.editComposition("Toggle Spatial Interpolation") { $0 = MotionPaths.toggleSpatialInterpolation(key, in: $0) }
                    refresh()
                    return
                }
                guard let base = session.beginInteractiveEdit() else { return }
                switch hit {
                case .key(let key, let parentWorld):
                    selectedMotionKeys = e.shift ? selectedMotionKeys.symmetricDifference([key]) : [key]
                    gesture = .motionKey(key, parentWorld: parentWorld, start: p, base: base)
                case .tangent(let key, let outgoing, let parentWorld):
                    gesture = .motionTangent(key, outgoing: outgoing, parentWorld: parentWorld, base: base)
                }
                return
            }
            // Mask and shape paths of selected layers.
            let paths = editablePaths()
            if let part = PathEditing.hit(p, paths: paths, selectedVertices: selectedVertices, slop: slop) {
                pathMouseDown(part, e: e, p: p, paths: paths)
                return
            }
            // Handles of selected layers.
            if let (id, handle) = self.handle(at: p, poses: selectedPoses) {
                gesture = .press(start: e.location, then: .move(layer: id, handle: handle, clickedLayer: nil))
                return
            }
        }

        // Layers: the top-most under the pointer.
        let cycling = lastClick.map { $0.point.distance(to: e.location) <= 3 } ?? false
        let underList = LayerGeometry.layers(at: p, in: composition, evaluator: evaluator, at: time, cache: boundsCache)
        var under = underList.first
        // Clicking again where a layer beneath was reached keeps hold of it (a drag moves it).
        if cycling, session.selection.layerIDs.count == 1, let current = session.selection.layerIDs.first, underList.contains(current) {
            under = current
        }
        if let under {
            if e.clickCount >= 2 {
                if let nested = composition.layer(under)?.source.compositionID {
                    session.activateComposition(nested)
                    return
                }
                if composition.layer(under)?.source.text != nil {
                    beginEditing(layerID: under, at: p)
                    return
                }
                // Double-click a path: a free-transform box around its points.
                if let editable = paths(near: p) {
                    let refs = PathEditing.allVertices(of: [editable])
                    freeTransform = (refs, Rect(enclosing: PathEditing.points(of: refs, paths: [editable])))
                    refresh()
                    return
                }
            }
            if e.shift {
                // ⇧ adds a layer; on a selected one, a click takes it out and a drag moves (constrained).
                lastClick = (e.location, under)
                if session.selection.layerIDs.contains(under) {
                    gesture = .press(start: e.location, then: .move(layer: under, handle: .body, clickedLayer: nil, deselects: true))
                } else {
                    select([under], additive: true)
                    gesture = .press(start: e.location, then: .move(layer: under, handle: .body, clickedLayer: nil))
                }
                return
            }
            let selected = session.selection.layerIDs
            // A click (not a drag) where the selection already is reaches the layer beneath.
            let clickedLayer: UUID? = cycling && selected.count == 1 ? under : nil
            if !selected.contains(under) {
                select([under], additive: false)
                lastClick = (e.location, under)
                gesture = .press(start: e.location, then: .move(layer: under, handle: .body, clickedLayer: nil))
            } else {
                gesture = .press(start: e.location, then: .move(layer: under, handle: .body, clickedLayer: clickedLayer))
                lastClick = (e.location, under)
            }
            return
        }
        lastClick = nil
        if !e.shift { select([], additive: false) }
        gesture = .press(start: e.location, then: .marquee(additive: e.shift))
    }

    private func select(_ ids: Set<UUID>, additive: Bool) {
        var s = additive ? session.selection : Selection()
        if additive { s.layerIDs.formUnion(ids) } else { s.layerIDs = ids }
        if s != session.selection {
            session.selection = s
            selectedVertices = []
            selectedMotionKeys = []
        }
        refresh()
    }

    private func click(_ pending: Pending, e: PointerEvent, p: Vec2) {
        switch pending {
        case .move(let layer, let handle, let clickedLayer, let deselects):
            if deselects {
                var s = session.selection
                s.layerIDs.remove(layer)
                session.selection = s
                refresh()
                return
            }
            guard handle == .body, let clickedLayer, let composition = composition() else { return }
            // Clicked again in the same place: select the next layer beneath.
            if let next = LayerGeometry.clickTarget(at: p, current: [clickedLayer], cycling: true, in: composition, evaluator: evaluator,
                                                    at: time, cache: boundsCache), next != layer {
                select([next], additive: false)
                lastClick = (e.location, next)
            }
        case .marquee, .rotate, .anchor:
            break
        case .vertices(let refs):
            if !e.shift { selectedVertices = refs }
        }
    }

    private func beginDrag(_ pending: Pending, from start: Vec2) {
        guard let composition = composition() else { gesture = nil; return }
        switch pending {
        case .marquee(let additive):
            gesture = .marquee(start: start, current: start, additive: additive, base: session.selection.layerIDs)
        case .move(let layer, let handle, _, _):
            beginTransform(layer: layer, handle: handle, start: start, composition: composition)
        case .rotate(let layer):
            beginTransform(layer: layer, handle: .rotate(0), start: start, composition: composition)
        case .anchor(let layer):
            beginTransform(layer: layer, handle: .anchor, start: start, composition: composition)
        case .vertices(let refs):
            guard let base = session.beginInteractiveEdit() else { gesture = nil; return }
            let paths = editablePaths()
            let targets = SnapTargets.make(compositionSize: composition.size, others: otherPoses(excluding: [], in: composition),
                                           guides: state.showsGuides ? state.guides(in: composition.id) : [])
            gesture = .vertices(refs, paths: paths, start: start, base: base, snap: targets)
        }
    }

    private func otherPoses(excluding ids: Set<UUID>, in composition: Composition) -> [LayerPose] {
        let others = Set(composition.layers.map(\.id)).subtracting(ids)
        return Array(poses(for: others, in: composition).values)
    }

    private func beginTransform(layer: UUID, handle: TransformHandle, start: Vec2, composition: Composition) {
        let selection = session.selection.layerIDs.contains(layer) ? session.selection.layerIDs : [layer]
        let ids = Set(TransformDrag.topLevel(selection, in: composition))
        guard !ids.isEmpty, let base = session.beginInteractiveEdit() else { gesture = nil; return }
        var poses = self.poses(for: ids.union([layer]), in: composition)
        if poses[layer] == nil { poses.merge(self.poses(for: [layer], in: composition)) { a, _ in a } }
        let drag = TransformDrag(base: base, time: time, poses: poses, selection: selection, primary: layer, handle: handle, start: start)
        var snap: SnapContext?
        let isScaleHandle: Bool = switch handle { case .corner, .edge: true; default: false }
        if isScaleHandle {
            // A scale handle snaps too (to the same targets as a moved box).
            snap = SnapContext(targets: SnapTargets.make(compositionSize: composition.size, others: otherPoses(excluding: Set(drag.layerIDs), in: composition),
                                                         guides: state.showsGuides ? state.guides(in: composition.id) : []),
                               box: Rect(x: start.x, y: start.y, width: 0, height: 0), points: [])
        } else if handle == .body || handle == .anchor {
            let moving = drag.layerIDs.compactMap { poses[$0] }
            let box = moving.map(\.compositionBox).reduce(nil as Rect?) { acc, next in acc.map { $0.union(next) } ?? next } ?? Rect(x: start.x, y: start.y, width: 0, height: 0)
            let targets = SnapTargets.make(compositionSize: composition.size, others: otherPoses(excluding: Set(drag.layerIDs), in: composition),
                                           guides: state.showsGuides ? state.guides(in: composition.id) : [])
            snap = SnapContext(targets: targets, box: handle == .anchor ? Rect(x: moving.first?.anchorInComposition.x ?? 0,
                                                                                 y: moving.first?.anchorInComposition.y ?? 0, width: 0, height: 0) : box,
                               points: handle == .anchor ? [] : moving.map(\.anchorInComposition))
        }
        gesture = .transform(drag, snap: snap)
    }

    private func snapsNow(_ e: PointerEvent) -> Bool { session.isSnappingEnabled != e.command }

    private func previewTransform(_ drag: inout TransformDrag, snap: SnapContext?, pointer p: Vec2, e: PointerEvent) {
        snapLines = []
        switch drag.handle {
        case .body, .anchor:
            var delta = p - drag.start
            if e.shift { delta = TransformDrag.constrained(delta) }
            if let snap, snapsNow(e) {
                let r = Snapping.snapMove(box: snap.box, points: snap.points, delta: delta, targets: snap.targets,
                                          threshold: mapping.pixels(Theme.Viewer.snapDistance))
                delta += r.offset
                snapLines = r.lines
            }
            preview(drag.handle == .anchor ? drag.anchorMoved(by: delta) : drag.moved(by: delta))
        case .corner, .edge:
            // The handle snaps to edges, centres, anchors and guides as a moved box does (⌘ is "about the
            // opposite corner" here, so it doesn't also invert snapping).
            var pointer = p
            if let snap, session.isSnappingEnabled {
                // The drag puts the handle at the pointer, so the pointer is what snaps.
                let r = Snapping.snapPoint(p, targets: snap.targets, threshold: mapping.pixels(Theme.Viewer.snapDistance))
                pointer = p + r.offset
                snapLines = r.lines
            }
            let f = drag.scaleFactors(pointer: pointer, proportional: e.shift, aboutOpposite: e.command)
            preview(drag.scaled(by: f, aboutOpposite: e.command))
        case .rotate:
            drag.track(pointer: p)
            preview(drag.rotated(stepped: e.shift))
        }
    }

    private func applyMarquee(_ rect: Rect, additive: Bool, base: Set<UUID>) {
        guard let composition = composition() else { return }
        let touched = LayerGeometry.layers(touching: rect, in: composition, evaluator: evaluator, at: time, cache: boundsCache)
        var s = session.selection
        s.layerIDs = additive ? base.union(touched) : touched
        if s != session.selection { session.selection = s }
        refresh()
    }

    // MARK: Paths with the Selection tool

    private func pathMouseDown(_ part: PathPart, e: PointerEvent, p: Vec2, paths: [EditablePath]) {
        switch part {
        case .vertex(let ref):
            if e.shift {
                selectedVertices = selectedVertices.symmetricDifference([ref])
                return
            }
            let refs = selectedVertices.contains(ref) ? selectedVertices : [ref]
            if !selectedVertices.contains(ref) { selectedVertices = [ref] }
            selectMask(of: ref)
            gesture = .press(start: e.location, then: .vertices(refs))
        case .inTangent(let ref), .outTangent(let ref):
            guard let base = session.beginInteractiveEdit() else { return }
            var outgoing = false
            if case .outTangent = part { outgoing = true }
            gesture = .pathTangent(ref, outgoing: outgoing, paths: paths, base: base)
        case .segment(let layerID, let property, let contour, let segment, _):
            guard let editable = paths.first(where: { $0.layerID == layerID && $0.property == property }) else { return }
            if e.clickCount >= 2 {
                let refs = PathEditing.allVertices(of: [editable])
                freeTransform = (refs, Rect(enclosing: PathEditing.points(of: refs, paths: [editable])))
                selectedVertices = refs
                return
            }
            let count = editable.path.contours[contour].vertices.count
            let ends: Set<VertexRef> = [VertexRef(layerID: layerID, property: property, contour: contour, vertex: segment),
                                        VertexRef(layerID: layerID, property: property, contour: contour, vertex: (segment + 1) % count)]
            selectedVertices = e.shift ? selectedVertices.union(ends) : ends
            if let first = ends.first { selectMask(of: first) }
            gesture = .press(start: e.location, then: .vertices(selectedVertices))
        }
    }

    private func selectMask(of ref: VertexRef) {
        guard ref.property.first == "masks", ref.property.components.count >= 2, let id = UUID(uuidString: ref.property.components[1]) else { return }
        var s = session.selection
        s.maskIDs = [id]
        if s != session.selection { session.selection = s }
    }

    private func paths(near p: Vec2) -> EditablePath? {
        let paths = editablePaths()
        guard case .segment(let layerID, let property, _, _, _)? = PathEditing.hit(p, paths: paths, selectedVertices: [], slop: slop) else { return nil }
        return paths.first { $0.layerID == layerID && $0.property == property }
    }

    private func freeTransformHandle(at p: Vec2, box: Rect) -> TransformHandle? {
        let m = mapping
        for i in 0..<4 {
            if let h = TransformHandle.corner(i).point(in: box), m.view(h).distance(to: m.view(p)) <= Theme.Viewer.hitSlop { return .corner(i) }
            if let h = TransformHandle.edge(i).point(in: box), m.view(h).distance(to: m.view(p)) <= Theme.Viewer.hitSlop { return .edge(i) }
        }
        if box.insetBy(-slop).containsInclusive(p) { return .body }
        // Just outside a corner: rotate the points about the box's centre.
        for i in 0..<4 where m.view(box.corners[i]).distance(to: m.view(p)) <= Theme.Viewer.rotateReach { return .rotate(i) }
        return nil
    }

    /// The free-transform box's drag: move inside, scale from a handle (about the opposite side;
    /// ⌥ about the centre; ⇧ proportional).
    private func freeTransformed(_ drag: FreeTransformDrag, pointer p: Vec2, e: PointerEvent) -> Composition {
        let transform: Affine2
        switch drag.handle {
        case .corner, .edge:
            guard let h = drag.handle.point(in: drag.box) else { return drag.base }
            let o = e.option ? drag.box.center : (drag.handle.opposite.point(in: drag.box) ?? drag.box.center)
            let axes = drag.handle.axes
            let d = h - o
            var f = Vec2(axes.x && abs(d.x) > 1e-9 ? (p.x - o.x) / d.x : 1, axes.y && abs(d.y) > 1e-9 ? (p.y - o.y) / d.y : 1)
            if e.shift { let u = axes.x && axes.y ? max(abs(f.x), abs(f.y)) * (f.x < 0 ? -1 : 1) : (axes.x ? f.x : f.y); f = Vec2(u, u) }
            transform = Affine2.translation(o) * Affine2.scale(f) * Affine2.translation(-o)
        case .rotate:
            // About the centre (⌥: about the opposite corner is After Effects' scale gesture, not rotation);
            // ⇧ in 45° steps.
            let c = drag.box.center
            var degrees = (atan2(p.y - c.y, p.x - c.x) - atan2(drag.start.y - c.y, drag.start.x - c.x)) * 180 / .pi
            if e.shift { degrees = (degrees / 45).rounded() * 45 }
            transform = Affine2.translation(c) * Affine2.rotation(degrees: degrees) * Affine2.translation(-c)
        default:
            var delta = p - drag.start
            if e.shift { delta = TransformDrag.constrained(delta) }
            transform = .translation(delta)
        }
        let edited = PathEditing.transformVertices(drag.refs, in: drag.base, paths: drag.paths, at: time) { _ in transform }
        let corners = drag.box.corners.map(transform.apply)
        freeTransform = (drag.refs, Rect(enclosing: corners))
        return edited
    }

    // MARK: Motion paths

    private enum MotionHit {
        case key(KeyframeLocator, Affine2)
        case tangent(KeyframeLocator, outgoing: Bool, Affine2)
    }

    private func motionHit(_ p: Vec2) -> MotionHit? {
        for path in currentMotionPaths() {
            for key in path.keys {
                let locator = key.locator(layerID: path.layerID)
                if let h = key.outHandle, simd_length(h - p) <= slop { return .tangent(locator, outgoing: true, path.parentWorld) }
                if let h = key.inHandle, simd_length(h - p) <= slop { return .tangent(locator, outgoing: false, path.parentWorld) }
            }
            for key in path.keys where simd_length(key.point - p) <= slop {
                return .key(key.locator(layerID: path.layerID), path.parentWorld)
            }
        }
        return nil
    }

    private struct MotionPathKey: Equatable {
        var position: AnimatedProperty
        /// Separated Position's dimensions (nil while joined).
        var separated: SeparatedPosition?
        var startTime: MediaTime
        var parentWorld: Affine2
        var rate: FrameRate
    }

    func currentMotionPaths() -> [MotionPath] {
        guard state.showsLayerControls, let composition = composition() else { return [] }
        let selected = session.selection.layerIDs
        let evaluator = self.evaluator
        return composition.layers.filter { selected.contains($0.id) && MotionPaths.hasPath($0) }.compactMap { layer in
            let parentWorld = layer.parentID.map { Affine2(evaluator.worldMatrix(of: $0, in: composition.id, at: time)) } ?? .identity
            let key = MotionPathKey(position: layer.transform.position, separated: layer.transform.separatedPosition, startTime: layer.startTime,
                                    parentWorld: parentWorld, rate: composition.frameRate)
            // An expression on position (or a dimension of it) can change the path at any time: not cached.
            let hasExpression = layer.positionPaths.contains { layer.property(at: $0)?.expression != nil }
            if !hasExpression, let cached = motionPathCache[layer.id], cached.key == key { return cached.path }
            let path = MotionPaths.build(layer, in: composition, evaluator: evaluator, parentWorld: parentWorld)
            motionPathCache[layer.id] = (key, path)
            return path
        }
    }

    // MARK: Effect points

    private struct EffectPointHit {
        var layerID: UUID
        var path: PropertyPath
        var world: Affine2
        var point: Vec2
    }

    private func effectPoints(composition: Composition) -> [EffectPointHit] {
        let selectedEffects = session.selection.effectIDs
        guard !selectedEffects.isEmpty else { return [] }
        var result: [EffectPointHit] = []
        for layer in composition.layers where session.selection.layerIDs.contains(layer.id) {
            let world = Affine2(evaluator.worldMatrix(of: layer.id, in: composition.id, at: time))
            for effect in layer.effects where selectedEffects.contains(effect.id) {
                guard let descriptor = EffectCatalog.descriptor(for: effect.typeID) else { continue }
                for spec in descriptor.parameters where spec.kind == .vec2 && spec.isSpatial {
                    let path = PropertyPath(["effects", effect.id.uuidString, spec.id])
                    guard let v = evaluator.value(of: PropertyAddress(compositionID: composition.id, layerID: layer.id, path: path), at: time)?.vec2 else { continue }
                    result.append(EffectPointHit(layerID: layer.id, path: path, world: world, point: world.apply(v)))
                }
            }
        }
        return result
    }

    private func effectPointHit(_ p: Vec2, composition: Composition) -> EffectPointHit? {
        effectPoints(composition: composition).first { simd_length($0.point - p) <= slop * 1.5 }
    }

    // MARK: Pen

    private func penMouseDown(_ e: PointerEvent, p: Vec2, composition: Composition) {
        endTextEditing(commit: true)
        if var draft = penDraft {
            let local = draft.toComposition.inverse.apply(p)
            let localSlop = slop / max(sqrt(abs(draft.toComposition.determinant)), 1e-9)
            if draft.closes(at: local, slop: localSlop) {
                draft.isClosed = true
                penDraft = draft
                gesture = .pen(draggingVertex: 0, start: p)
            } else {
                draft.addVertex(at: local)
                penDraft = draft
                gesture = .pen(draggingVertex: draft.vertices.count - 1, start: p)
            }
            refresh()
            return
        }
        // On a selected layer's path: add, delete or convert a vertex.
        let paths = editablePaths()
        if let part = PathEditing.hit(p, paths: paths, selectedVertices: [], slop: slop) {
            switch part {
            case .vertex(let ref):
                if e.command {
                    session.editComposition("Delete Vertex") { $0 = PathEditing.deleteVertex(ref, in: $0, at: time) }
                    selectedVertices = []
                    refresh()
                    return
                }
                if e.option {
                    session.editComposition("Convert Vertex") { $0 = PathEditing.convertVertex(ref, in: $0, at: time) }
                    refresh()
                    return
                }
            case .segment(let layerID, let property, let contour, let segment, let t):
                guard let base = composition as Composition?,
                      let (edited, ref) = PathEditing.insertVertex(layerID: layerID, property: property, contour: contour, segment: segment, t: t,
                                                                   in: base, at: time) else { return }
                session.editComposition("Add Vertex") { $0 = edited }
                selectedVertices = [ref]
                refresh()
                return
            default:
                break
            }
        }
        // On a motion path: a keyframe at that moment.
        if let hit = motionPathPoint(p) {
            let paths = composition.layer(hit.layerID)?.positionPaths ?? [.position]
            session.editComposition("Add Keyframe") { c in for path in paths { c.addKeyframe(at: hit.time, to: path, layer: hit.layerID) } }
            refresh()
            return
        }
        // Start a new path.
        let target = ShapeTools.target(selection: session.selection.layerIDs, in: composition, mode: state.shapeToolMode)
        let toComposition: Affine2
        switch target {
        case .mask(let id), .shapeGroup(let id):
            toComposition = Affine2(evaluator.worldMatrix(of: id, in: composition.id, at: time))
            guard toComposition.isInvertible else { return }
        case .newShapeLayer:
            toComposition = PenDraft.newLayerSpace(composition)
        }
        var draft = PenDraft(target: target, toComposition: toComposition)
        draft.addVertex(at: toComposition.inverse.apply(p))
        penDraft = draft
        gesture = .pen(draggingVertex: 0, start: p)
        refresh()
    }

    /// The motion-path dot under `p`: which layer and which moment.
    private func motionPathPoint(_ p: Vec2) -> (layerID: UUID, time: MediaTime)? {
        guard let composition = composition() else { return nil }
        let rate = composition.frameRate
        for path in currentMotionPaths() where path.dots.count > 1 {
            let first = rate.frameIndex(at: path.firstTime)
            let stride = max(1, (path.keys.count > 1 ? (rate.frameIndex(at: path.keys.last!.time) - first + 1) : 1) / max(path.dots.count, 1))
            for i in 1..<path.dots.count {
                let (d, t) = Geometry2D.distance(p, toSegment: path.dots[i - 1], path.dots[i])
                if d <= slop {
                    let frame = first + (i - 1) * stride + (t >= 0.5 ? stride : 0)
                    return (path.layerID, rate.time(ofFrame: frame))
                }
            }
        }
        return nil
    }

    /// Ends the pen's path: writes it (one undo step) when it has enough points.
    func finishPen() {
        guard let draft = penDraft else { return }
        penDraft = nil
        guard let composition = composition(), let made = draft.commit(to: composition, fill: state.shapeFill, stroke: state.shapeStroke,
                                                                       strokeWidth: state.shapeStrokeWidth) else { refresh(); return }
        let name: String = if case .mask = draft.target { "New Mask" } else { "New Shape" }
        if session.editComposition(name, { $0 = made.composition }) {
            var s = Selection()
            s.layerIDs = [made.layerID]
            if case .mask = draft.target { s.maskIDs = [made.itemID] } else { s.shapeItemIDs = [made.itemID] }
            session.selection = s
        }
        refresh()
    }

    // MARK: Shape tools

    private func shapeMouseDown(_ e: PointerEvent, p: Vec2, composition: Composition) {
        guard let kind = ShapeKind(effectiveTool) else { return }
        let target = ShapeTools.target(selection: session.selection.layerIDs, in: composition, mode: state.shapeToolMode)
        let toComposition: Affine2
        switch target {
        case .mask(let id), .shapeGroup(let id):
            toComposition = Affine2(evaluator.worldMatrix(of: id, in: composition.id, at: time))
            guard toComposition.isInvertible else { return }
        case .newShapeLayer:
            toComposition = PenDraft.newLayerSpace(composition)
        }
        guard let base = session.beginInteractiveEdit() else { return }
        let start = toComposition.inverse.apply(p)
        var draft = ShapeDraft(kind: kind, start: start, current: start)
        draft.points = state.polystarPoints
        draftAdjust = (nil, nil)
        gesture = .shape(draft, target: target, toTarget: toComposition.inverse, base: base, ids: (UUID(), UUID()))
    }

    /// Up and down arrows while drawing: rounder corners or more points.
    private func adjustDraft(_ step: Int) -> Bool {
        guard case .shape(var draft, let target, let toTarget, let base, let ids) = gesture else { return false }
        switch draft.kind {
        case .roundedRectangle:
            let side = min(draft.rect.width, draft.rect.height)
            let r = (draftAdjust.roundness ?? draft.effectiveRoundness) + Double(step) * max(side * 0.05, 1)
            draftAdjust.roundness = min(max(r, 0), side / 2)
            draft.roundness = draftAdjust.roundness
        case .polygon, .star:
            let n = min(max((draftAdjust.points ?? draft.points) + step, 3), 100)
            draftAdjust.points = n
            draft.points = n
            state.polystarPoints = n
        default:
            return true
        }
        gesture = .shape(draft, target: target, toTarget: toTarget, base: base, ids: ids)
        if let made = ShapeTools.apply(draft, target: target, to: base, fill: state.shapeFill, stroke: state.shapeStroke,
                                       strokeWidth: state.shapeStrokeWidth, ids: ids) {
            preview(made.composition)
        }
        return true
    }

    /// Double-clicking a shape tool: a mask the size of the selected layer, or a shape the size of
    /// the composition.
    func makeFullSizeShape(_ tool: Tool) {
        guard let kind = ShapeKind(tool), let composition = composition() else { return }
        let target = ShapeTools.target(selection: session.selection.layerIDs, in: composition, mode: state.shapeToolMode)
        let bounds: Rect
        switch target {
        case .mask(let id):
            bounds = evaluator.contentBounds(of: id, in: composition.id, at: time)
        case .shapeGroup, .newShapeLayer:
            let space: Affine2
            if case .shapeGroup(let id) = target { space = Affine2(evaluator.worldMatrix(of: id, in: composition.id, at: time)).inverse }
            else { space = PenDraft.newLayerSpace(composition).inverse }
            bounds = Rect(enclosing: Rect(x: 0, y: 0, width: Double(composition.size.width), height: Double(composition.size.height)).corners.map(space.apply))
        }
        let draft = ShapeTools.fullSizeDraft(kind, bounds: bounds)
        guard let made = ShapeTools.apply(draft, target: target, to: composition, fill: state.shapeFill, stroke: state.shapeStroke,
                                          strokeWidth: state.shapeStrokeWidth, ids: (UUID(), UUID())) else { return }
        let name: String = if case .mask = target { "New Mask" } else { "New Shape" }
        if session.editComposition(name, { $0 = made.composition }) {
            var s = Selection()
            s.layerIDs = [made.layerID]
            session.selection = s
        }
        refresh()
    }

    // MARK: Text

    /// The pose of the layer whose text is edited (its projection maps the text's plane).
    private func textPose(_ layerID: UUID) -> LayerPose? {
        guard let composition = composition(), let layer = composition.layer(layerID) else { return nil }
        return LayerGeometry.pose(of: layer, in: composition, evaluator: evaluator, at: time, cache: boundsCache)
    }

    private func textHit(_ p: Vec2, editing: TextEditController) -> Bool {
        guard let pose = textPose(editing.layerID), let local = pose.layerPoint(p) else { return false }
        if let composition = composition(), let onPath = textPathMapping(editing, in: composition) {
            // On a path: near any character where it is drawn along the path.
            let reach = editing.document.style.fontSize
            return (0...editing.length).contains { i in
                let r = editing.layout.caret(at: i, style: editing.style(at: i))
                return simd_length(onPath.point(Vec2(r.minX, r.minY + r.height / 2)) - local) <= reach
            }
        }
        var box = editing.layout.bounds
        if let size = editing.document.boxSize { box = box.union(Rect(x: 0, y: 0, width: size.x, height: size.y)) }
        // Eight view points of slack, in the text's own pixels where the pointer is.
        let reach = pose.layerPoint(p + Vec2(mapping.pixels(8), 0)).map { simd_length($0 - local) } ?? 0
        let margin = max(editing.document.style.fontSize * 0.3, reach)
        return box.insetBy(-margin).containsInclusive(local)
    }

    /// The box text handle under a composition point, if any (where the handles are drawn).
    private func textBoxHandle(at p: Vec2, size: Vec2, editing: TextEditController) -> TextBoxHandle? {
        guard let pose = textPose(editing.layerID) else { return nil }
        let box = Rect(x: 0, y: 0, width: size.x, height: size.y)
        let pointer = mapping.view(p)
        return TextBoxHandle.allCases.first { handle in
            pose.point(handle.point(in: box)).map { mapping.view($0).distance(to: pointer) <= Theme.Viewer.hitSlop } ?? false
        }
    }

    /// The path a text being edited is laid along, at the playhead (nil when it is on none).
    func textPathMapping(_ text: TextEditController, in composition: Composition) -> TextPathMapping? {
        guard let layer = composition.layer(text.layerID), layer.source.text?.pathOptions != nil, !text.layout.lines.isEmpty else { return nil }
        var shown = layer
        if case .text(var data) = shown.source { data.sourceText.base = .text(text.document); shown.source = .text(data) }
        return TextPathMapping(layer: shown, document: text.document, layout: text.layout, evaluator: evaluator, compositionID: composition.id, time: time)
    }

    /// The character boundary under a composition point: on a path, the caret drawn nearest the point.
    private func textIndex(at p: Vec2, _ text: TextEditController) -> Int {
        let local = textPoint(p)
        guard let composition = composition(), let mapping = textPathMapping(text, in: composition) else { return text.index(at: local) }
        var best = 0, bestDistance = Double.infinity
        for i in 0...text.length {
            let r = text.layout.caret(at: i, style: text.style(at: i))
            let middle = mapping.point(Vec2(r.minX, r.minY + r.height / 2))
            let d = simd_length(middle - local)
            if d < bestDistance { bestDistance = d; best = i }
        }
        return best
    }

    private func textPoint(_ p: Vec2) -> Vec2 {
        guard let text, let pose = textPose(text.layerID) else { return p }
        return pose.layerPoint(p) ?? p
    }

    private func textMouseDown(_ e: PointerEvent, p: Vec2, composition: Composition) {
        if let text, let size = text.document.boxSize, let handle = textBoxHandle(at: p, size: size, editing: text),
           let pose = textPose(text.layerID), let start = pose.layerPoint(p), let position = TransformDrag.vec(composition, .position, text.layerID, at: time) {
            gesture = .textBox(handle, start: start, size: size, pose: pose, position: position)
            onTextNeedsFocus?()
            return
        }
        if let text, textHit(p, editing: text) {
            let i = textIndex(at: p, text)
            let granularity = min(e.clickCount, 3)
            text.markedRange = nil
            switch granularity {
            case 2: text.select(text.wordRange(at: i))
            case 3: text.select(text.lineRange(at: i))
            default:
                if e.shift { text.setSelection(anchor: text.anchor, head: i) } else { text.setSelection(anchor: i, head: i) }
            }
            gesture = .textSelect(granularity: granularity, anchor: granularity == 1 ? i..<i : text.selection)
            onTextNeedsFocus?()
            return
        }
        if text != nil {
            // A click away from the text being edited ends the edit and does nothing else: the Type
            // tool stays, and the next click makes or edits text.
            endTextEditing(commit: true)
            return
        }
        // An existing text layer under the pointer: edit it.
        let under = LayerGeometry.layers(at: p, in: composition, evaluator: evaluator, at: time, cache: boundsCache)
        if let id = under.first(where: { composition.layer($0)?.source.text != nil }) {
            beginEditing(layerID: id, at: p)
            return
        }
        gesture = .newText(start: p)
    }

    /// Starts editing an existing text layer with the caret nearest `p` (nil: at the end).
    func beginEditing(layerID: UUID, at p: Vec2? = nil) {
        endTextEditing(commit: true)
        guard let composition = composition(), let layer = composition.layer(layerID), !layer.switches.isLocked,
              let document = layer.property(at: .sourceText)?.value(at: layer.layerTime(at: time)).text else { return }
        guard session.beginInteractiveEdit() != nil else { return }
        let controller = TextEditController(layerID: layerID, document: document, isNewLayer: false)
        if let p, let local = textPose(layerID)?.layerPoint(p) {
            let i = controller.index(at: local)
            controller.setSelection(anchor: i, head: i)
        }
        attach(controller)
        var s = Selection()
        s.layerIDs = [layerID]
        session.selection = s
    }

    /// A click with the Type tool makes point text there; a drag makes box text.
    func beginNewText(at p: Vec2, box: Rect?) {
        guard let base = session.beginInteractiveEdit() else { return }
        var document = TextDocument(text: "")
        var origin = p
        if let box, box.width >= 1, box.height >= 1 {
            document.boxSize = Vec2(box.width, box.height)
            origin = Vec2(box.minX, box.minY)
        }
        var layer = Layer.text(document, name: "Text", position: origin, in: base)
        layer.name = "Text"
        var edited = base
        edited.insertLayer(layer)
        session.previewInteractiveEdit(edited)
        let controller = TextEditController(layerID: layer.id, document: document, isNewLayer: true)
        attach(controller)
        var s = Selection()
        s.layerIDs = [layer.id]
        session.selection = s
    }

    private func attach(_ controller: TextEditController) {
        text = controller
        textTool = session.tool
        controller.onTextChange = { [weak self, weak controller] document in
            guard let self, let controller else { return }
            self.writeText(document, of: controller)
        }
        controller.onSelectionChange = { [weak self] in self?.textSelectionDidChange() }
        textSelectionDidChange()
        onTextEditingChange?(true)
    }

    private func writeText(_ document: TextDocument, of controller: TextEditController) {
        if !session.isEditingInteractively { _ = session.beginInteractiveEdit() }
        guard var composition = composition() else { return }
        TextEditController.write(document, to: controller.layerID, in: &composition, at: time)
        preview(composition)
    }

    private func textSelectionDidChange() {
        guard let text else { return }
        let facts = ViewerTextEditing(layerID: text.layerID, selectedRange: text.selection)
        if state.textEditing != facts { state.textEditing = facts }
        caretVisible = true
        refresh()
    }

    /// Ends in-place editing: commits the text as one undo step (an empty new layer is dropped),
    /// or puts everything back (`commit` false).
    func endTextEditing(commit: Bool) {
        guard let controller = text else { return }
        // Text still being composed by an input method is kept as typed.
        controller.markedRange = nil
        text = nil
        state.textEditing = nil
        onTextEditingChange?(false)
        let isEmpty = controller.string.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        if !commit || (controller.isNewLayer && isEmpty) {
            session.cancelInteractiveEdit()
            if controller.isNewLayer {
                var s = session.selection
                s.layerIDs.remove(controller.layerID)
                session.selection = s
            }
        } else {
            session.commitInteractiveEdit(controller.isNewLayer ? "New Text Layer" : "Edit Text")
        }
        refresh()
    }

    var textController: TextEditController? { text }

    /// Something else committed or undid while text is being edited: carry on from the new state.
    private func rebaseTextEditing() {
        guard let controller = text, !session.isEditingInteractively, !isDragging else { return }
        guard let composition = composition(), let layer = composition.layer(controller.layerID) else {
            // The layer is gone (undo of its creation, deleted): nothing to commit.
            text = nil
            state.textEditing = nil
            onTextEditingChange?(false)
            return
        }
        _ = session.beginInteractiveEdit()
        guard let committed = layer.property(at: .sourceText)?.value(at: layer.layerTime(at: time)).text else { return }
        guard committed != controller.document else { return }
        // Something changed only the styling (the text is still what editing began with): keep the
        // typing and take the new styling. Anything else (an undo, another text) wins outright.
        var merged = committed
        let original = controller.originalDocument, mine = controller.document
        if committed.text == original.text {
            // Field by field: whatever the other edit changed wins, the rest stays as edited here.
            merged.text = mine.text
            merged.runs = committed.runs == original.runs ? mine.runs : []
            merged.style = Self.merge(committed.style, original: original.style, mine: mine.style)
            if committed.justification == original.justification { merged.justification = mine.justification }
            if committed.boxSize == original.boxSize { merged.boxSize = mine.boxSize }
        }
        controller.adopt(merged, committed: committed)
        writeText(merged, of: controller)
    }

    /// A three-way merge of text styles: each attribute the other edit changed wins; the rest keep
    /// what was set while editing.
    static func merge(_ theirs: TextStyle, original: TextStyle, mine: TextStyle) -> TextStyle {
        var result = theirs
        func keep<T: Equatable>(_ key: WritableKeyPath<TextStyle, T>) {
            if theirs[keyPath: key] == original[keyPath: key] { result[keyPath: key] = mine[keyPath: key] }
        }
        keep(\.fontName); keep(\.fontSize); keep(\.fillColor); keep(\.strokeColor); keep(\.strokeWidth)
        keep(\.strokeOverFill); keep(\.tracking); keep(\.leading); keep(\.baselineShift); keep(\.horizontalScale)
        keep(\.verticalScale); keep(\.allCaps); keep(\.fauxBold); keep(\.fauxItalic)
        return result
    }

    // MARK: Guides

    func guide(at point: CGPoint) -> ViewerGuide? {
        guard state.showsGuides, let id = session.activeCompositionID else { return nil }
        let m = mapping
        return state.guides(in: id).first { g in
            switch g.axis {
            case .vertical: abs(m.view(Vec2(g.position, 0)).x - point.x) <= 3
            case .horizontal: abs(m.view(Vec2(0, g.position)).y - point.y) <= 3
            }
        }
    }

    /// Starts dragging a new guide out of a ruler (an interactive edit: one undo step on release).
    func beginNewGuide(_ axis: ViewerGuide.Axis, at point: CGPoint) {
        guard !state.locksGuides, let base = session.beginInteractiveEdit() else { return }
        state.showsGuides = true
        let guide = ViewerGuide(axis: axis, position: 0)
        gesture = .guide(id: guide.id, axis: axis, isNew: true, base: base)
        moveGuide(guide.id, axis: axis, base: base, to: mapping.composition(point))
    }

    /// The guide at `p` (whole composition pixels), applied to the drag's starting composition.
    private func moveGuide(_ guideID: UUID, axis: ViewerGuide.Axis, base: Composition, to p: Vec2) {
        var edited = base
        let position = (axis == .vertical ? p.x : p.y).rounded()
        if let index = edited.guides.firstIndex(where: { $0.id == guideID }) {
            edited.guides[index].position = position
        } else {
            edited.guides.append(ViewerGuide(id: guideID, axis: axis, position: position).saved)
        }
        preview(edited)
    }

    // MARK: Keys

    /// Handles a key the overlay received. Returns false to pass it on.
    func keyDown(keyCode: UInt16, characters: String, modifiers: NSEvent.ModifierFlags) -> Bool {
        let flags = modifiers.intersection([.shift, .command, .option, .control])
        if keyCode == 53 { return cancel() } // Escape
        if keyCode == 36 || keyCode == 76, penDraft != nil { finishPen(); return true } // Return, Enter
        if keyCode == 36 || keyCode == 76, freeTransform != nil { freeTransform = nil; refresh(); return true }
        // Arrows.
        let arrows: [UInt16: Vec2] = [123: Vec2(-1, 0), 124: Vec2(1, 0), 125: Vec2(0, 1), 126: Vec2(0, -1)]
        if let direction = arrows[keyCode], !flags.contains(.command) {
            if gesture != nil { return keyCode == 126 ? adjustDraft(1) : (keyCode == 125 ? adjustDraft(-1) : true) }
            return nudge(direction * (flags.contains(.shift) ? 10 : 1))
        }
        if keyCode == 51 || keyCode == 117, !selectedVertices.isEmpty { // Delete
            deleteSelectedVertices()
            return true
        }
        if keyCode == 49, flags.isEmpty { isSpaceHeld = true; return true } // Space: the Hand tool while held
        // Tool keys (V H Z W Y Q G ⌘T) are the menu bar's View ▸ Tools items, which set `session.tool`.
        return false
    }

    func keyUp(keyCode: UInt16) -> Bool {
        if keyCode == 49, isSpaceHeld {
            isSpaceHeld = false
            if case .pan = gesture { gesture = nil }
            return true
        }
        return false
    }

    /// Q: rectangle → rounded rectangle → ellipse → polygon → star → rectangle.
    static func nextShapeTool(after tool: Tool) -> Tool {
        let cycle: [Tool] = [.rectangle, .roundedRectangle, .ellipse, .polygon, .star]
        guard let i = cycle.firstIndex(of: tool) else { return .rectangle }
        return cycle[(i + 1) % cycle.count]
    }

    func setTool(_ tool: Tool) {
        if session.tool != tool { session.tool = tool }
        toolDidChange()
    }

    /// The session's tool changed (the toolbar, a tool key, the menu): finish what the old tool left open.
    func toolDidChange() {
        let tool = session.tool
        if tool != .pen { finishPen() }
        // Choosing another tool commits the text being edited (editing that began with the
        // Selection tool's double-click carries on while that tool stays).
        if let textTool, tool != textTool { endTextEditing(commit: true) }
        refresh()
    }

    /// ⌘A: every point of the paths being edited, or every layer.
    func selectAll() {
        if let text { text.selectAll(); return }
        if !selectedVertices.isEmpty {
            let layers = Set(selectedVertices.map(\.layerID))
            selectedVertices = PathEditing.allVertices(of: editablePaths().filter { layers.contains($0.layerID) })
            return
        }
        guard let composition = composition() else { return }
        var s = Selection()
        s.layerIDs = Set(composition.layers.filter { !$0.switches.isLocked }.map(\.id))
        session.selection = s
        refresh()
    }

    /// Arrow keys: selected vertices, keyframes, or layers move by 1 (⇧ 10) composition pixels.
    func nudge(_ delta: Vec2) -> Bool {
        guard let composition = composition() else { return false }
        if !selectedVertices.isEmpty {
            let paths = editablePaths()
            session.editComposition("Nudge Vertices") { $0 = PathEditing.moveVertices(selectedVertices, by: delta, in: $0, paths: paths, at: time) }
        } else if !selectedMotionKeys.isEmpty {
            let paths = currentMotionPaths()
            session.editComposition("Nudge Keyframes") { c in
                for key in selectedMotionKeys {
                    let world = paths.first { $0.layerID == key.layerID }?.parentWorld ?? .identity
                    c = MotionPaths.moveKey(key, by: delta, in: c, parentWorld: world)
                }
            }
        } else {
            let ids = TransformDrag.topLevel(session.selection.layerIDs, in: composition)
            guard !ids.isEmpty else { return false }
            let poses = self.poses(for: Set(ids), in: composition)
            let time = self.time
            session.editComposition("Nudge") { $0 = TransformDrag.move(ids, by: delta, in: $0, poses: poses, at: time) }
        }
        refresh()
        return true
    }

    func deleteSelectedVertices() {
        // Highest index first so earlier removals don't shift later ones.
        let refs = selectedVertices.sorted { ($0.contour, $0.vertex) > ($1.contour, $1.vertex) }
        session.editComposition("Delete Vertices") { c in for ref in refs { c = PathEditing.deleteVertex(ref, in: c, at: time) } }
        selectedVertices = []
    }

    // MARK: Zoom and scroll

    func setViewport(_ v: Viewport) {
        viewport = v
        onViewportChange?(v)
        refresh()
    }

    func currentPercent() -> Double {
        viewport.percent(viewSize: viewSize(), compositionSize: composition()?.size ?? .hd1080, backingScale: backingScale())
    }

    /// One zoom step in (> 0) or out, about a view point (nil: the view's centre).
    func zoom(by direction: Int, about point: CGPoint? = nil) {
        let size = viewSize()
        let target = viewport.steppedPercent(direction, current: currentPercent())
        zoom(to: target, about: point ?? CGPoint(x: size.width / 2, y: size.height / 2))
    }

    /// Zooms so the view rectangle `frame` fills the view, centred (the Zoom tool's marquee).
    func zoom(toFrame frame: CGRect) {
        let size = viewSize()
        guard frame.width > 0, frame.height > 0, size.width > 0, size.height > 0 else { return }
        let centre = CGPoint(x: frame.midX, y: frame.midY)
        let factor = min(size.width / frame.width, size.height / frame.height)
        zoom(to: currentPercent() * Double(factor), about: centre)
        var v = viewport
        v.pan(by: CGPoint(x: size.width / 2 - centre.x, y: size.height / 2 - centre.y), viewSize: size,
              compositionSize: composition()?.size ?? .hd1080, backingScale: backingScale())
        setViewport(v)
    }

    func zoom(to percent: Double, about point: CGPoint) {
        var v = viewport
        v.zoom(to: percent, about: point, viewSize: viewSize(), compositionSize: composition()?.size ?? .hd1080, backingScale: backingScale())
        setViewport(v)
    }

    /// Scroll pans; ⌥-scroll zooms about the pointer.
    func scroll(dx: CGFloat, dy: CGFloat, at point: CGPoint, modifiers: NSEvent.ModifierFlags) {
        if modifiers.contains(.option) {
            let factor = pow(1.01, Double(dy))
            zoom(to: currentPercent() * factor, about: point)
            return
        }
        var v = viewport
        v.pan(by: CGPoint(x: dx, y: dy), viewSize: viewSize(), compositionSize: composition()?.size ?? .hd1080, backingScale: backingScale())
        setViewport(v)
    }

    func magnify(by amount: CGFloat, at point: CGPoint) {
        zoom(to: currentPercent() * Double(1 + amount), about: point)
    }

    // MARK: Interactive edits

    private func preview(_ composition: Composition) {
        // The session's change notification rebuilds the overlay when the edit moved something it
        // draws; rebuild here only when it didn't (the gesture's own marks, such as snap lines, moved).
        let builds = activity.overlayBuilds
        session.previewInteractiveEdit(composition)
        if activity.overlayBuilds == builds { refresh() }
    }

    private func commit(_ name: String) {
        session.commitInteractiveEdit(name)
        refresh()
    }

    // MARK: Following the session

    /// The project changed (an edit, a drag preview, undo): the full refresh.
    func projectDidChange() {
        compositionDidChange(.everything, composition: composition())
    }

    /// The active composition the overlay was last brought up to date with.
    private(set) var shownComposition: Composition?

    /// Follows one change of the shown composition (`damage` says what it touched) and rebuilds the
    /// overlay only when the change can have moved something the overlay draws.
    func compositionDidChange(_ damage: CompositionDamage, composition current: Composition?) {
        shownComposition = current
        guard !damage.isEmpty else { return }
        if let text, damage.touches(text.layerID) { rebaseTextEditing() }
        if damage.isEverything {
            if let draft = penDraft, case .mask(let id) = draft.target, current?.layer(id) == nil { penDraft = nil }
            let existing = Set(current?.layers.map(\.id) ?? [])
            boundsCache.prune(keeping: existing)
            motionPathCache = motionPathCache.filter { existing.contains($0.key) }
            let kept = selectedVertices.filter { existing.contains($0.layerID) && session.selection.layerIDs.contains($0.layerID) }
            if kept != selectedVertices { selectedVertices = kept; return }
        }
        guard let current, overlayDepends(on: damage, in: current) else {
            activity.skippedChanges += 1
            return
        }
        refresh()
    }

    /// The layers whose geometry the overlay draws: the selection, nulls (always outlined), the layer
    /// whose text is being edited, the tracked layer and a point pick's layer — with their parents.
    func drawnLayers(in composition: Composition) -> Set<UUID> {
        var drawn = session.selection.layerIDs
        for layer in composition.layers where layer.source == .null { drawn.insert(layer.id) }
        if let id = text?.layerID { drawn.insert(id) }
        if let id = session.tracking.layerID { drawn.insert(id) }
        if let id = state.pointPick?.layerID { drawn.insert(id) }
        return composition.withAncestors(drawn)
    }

    /// True when `damage` can have changed something the overlay shows. A drawn layer (or a parent of
    /// one) that changed beyond property values, or in a property that moves its outline, paths or
    /// points, does; so does any change while a drawn layer has an expression (it may read anything).
    func overlayDepends(on damage: CompositionDamage, in composition: Composition) -> Bool {
        if damage.isEverything { return true }
        guard !damage.layers.isEmpty else { return false }
        let drawn = drawnLayers(in: composition)
        for id in drawn {
            if let layer = composition.layer(id), layer.hasAnyExpression { return true }
        }
        for (id, edit) in damage.layers where drawn.contains(id) {
            switch edit {
            case .none: continue
            case .other: return true
            case .properties(let paths):
                guard let layer = composition.layer(id) else { return true }
                if paths.contains(where: { Self.overlayShows($0, of: layer) }) { return true }
            }
        }
        return false
    }

    /// False for properties that change only how a layer looks, never where its outline, anchor,
    /// paths or points are: opacity, audio levels, and effect parameters that aren't points.
    static func overlayShows(_ path: PropertyPath, of layer: Layer) -> Bool {
        switch path.first {
        case "transform": return path != .opacity
        case "audio": return false
        case "effects":
            guard let spec = layer.spec(at: path) else { return true }
            return spec.kind == .vec2 || spec.kind == .vec3
        default: return true
        }
    }

    /// What the viewer did, for the bench and tests (see `ViewerActivity`).
    var activity = ViewerActivity()

    func selectionDidChange() {
        let layers = session.selection.layerIDs
        if selectedVertices.contains(where: { !layers.contains($0.layerID) }) { selectedVertices = selectedVertices.filter { layers.contains($0.layerID) } }
        if selectedMotionKeys.contains(where: { !layers.contains($0.layerID) }) { selectedMotionKeys = selectedMotionKeys.filter { layers.contains($0.layerID) } }
        if session.tool != .pen, penDraft != nil { finishPen() }
        refresh()
    }

    // MARK: The tracker's region

    /// The tracked layer's pose while the tracker is in use on a layer of this composition.
    private func trackedPose(in composition: Composition) -> LayerPose? {
        guard let id = session.tracking.layerID, let layer = composition.layer(id) else { return nil }
        return LayerGeometry.pose(of: layer, in: composition, evaluator: evaluator, at: time, cache: boundsCache)
    }

    /// The region's handle (or its inside) under a composition point while the region is being placed.
    private func trackRegionHit(_ p: Vec2, composition: Composition) -> (handle: TextBoxHandle?, start: Vec2, region: Rect, pose: LayerPose)? {
        let tracking = session.tracking
        guard tracking.isChoosingRegion, let region = tracking.region, let pose = trackedPose(in: composition), let start = pose.layerPoint(p) else { return nil }
        let pointer = mapping.view(p)
        for handle in TextBoxHandle.allCases {
            let local = handle.point(in: Rect(x: 0, y: 0, width: region.width, height: region.height)) + Vec2(region.x, region.y)
            if let drawn = pose.point(local), mapping.view(drawn).distance(to: pointer) <= Theme.Viewer.hitSlop { return (handle, start, region, pose) }
        }
        return region.containsInclusive(start) ? (nil, start, region, pose) : nil
    }

    /// The region with its handles while it is placed, and the analysed path with the point at the
    /// playhead, drawn over the tracked layer through its projection.
    private func addTracking(to s: inout OverlayScene, composition: Composition) {
        let tracking = session.tracking
        guard let pose = trackedPose(in: composition) else { return }
        if tracking.isChoosingRegion, let region = tracking.region {
            let outline = region.corners.compactMap { pose.point($0) }
            let handles = TextBoxHandle.allCases.compactMap { handle in
                pose.point(handle.point(in: Rect(x: 0, y: 0, width: region.width, height: region.height)) + Vec2(region.x, region.y))
            }
            s.trackRegion = OverlayScene.TrackRegion(outline: outline, handles: handles)
        }
        if !tracking.path.isEmpty {
            s.trackPath = tracking.path.compactMap { pose.point($0.point) }
            let frame = composition.frameRate.floor(time)
            s.trackPoint = tracking.path.last(where: { $0.time <= frame }).flatMap { pose.point($0.point) }
        }
    }

    // MARK: The scene

    /// Rebuilds what the overlay shows and tells the host when it changed.
    func refresh() {
        activity.overlayBuilds += 1
        let next = buildScene()
        guard next != scene else { return }
        activity.overlayRedraws += 1
        scene = next
        onSceneChange?(next)
    }

    func buildScene() -> OverlayScene {
        var s = OverlayScene()
        s.mapping = mapping
        s.backingScale = backingScale()
        guard let composition = composition() else { return s }
        s.compositionSize = composition.size
        s.guides = state.showsGuides ? state.guides(in: composition.id) : []
        s.guidesLocked = state.locksGuides
        s.grid = state.showsGrid ? (state.gridSpacing, state.gridSubdivisions) : nil
        s.pixelGrid = mapping.scale >= Theme.Viewer.pixelGridMinimum
        s.snapLines = snapLines
        if case .marquee(let start, let current, _, _) = gesture { s.marquee = Rect(from: start, to: current) }
        if case .zoomMarquee(let start, let current, _) = gesture { s.marquee = Rect(from: start, to: current) }
        if let pick = state.pointPick, let layer = composition.layer(pick.layerID) {
            s.pickLayer = LayerGeometry.pose(of: layer, in: composition, evaluator: evaluator, at: time, cache: boundsCache).corners
        }
        if let dropOutline { s.pickLayer = dropOutline }
        addTracking(to: &s, composition: composition)
        guard state.showsLayerControls else { return s }

        let selected = session.selection.layerIDs
        let evaluator = self.evaluator
        let editingTextLayer = text?.layerID
        let showsHandles = effectiveTool == .selection || effectiveTool == .rotate || effectiveTool == .anchorPoint
        for layer in composition.layers {
            let isSelected = selected.contains(layer.id)
            guard isSelected || layer.source == .null else { continue }
            guard layer.isActive(at: time), layer.source.camera == nil else { continue }
            let pose = LayerGeometry.pose(of: layer, in: composition, evaluator: evaluator, at: time, cache: boundsCache)
            if !isSelected {
                if layer.switches.isVisible { s.nulls.append(pose.corners) }
                continue
            }
            guard layer.id != editingTextLayer else { continue }
            var box = OverlayScene.LayerBox(id: layer.id, label: layer.label, corners: pose.corners, anchor: pose.anchorInComposition,
                                            isNull: pose.kind == .null, showsHandles: showsHandles && !pose.isLocked)
            if box.showsHandles {
                let r = pose.bounds
                for (handle, point) in LayerGeometry.handles(of: pose) {
                    switch handle {
                    case .corner: box.cornerHandles.append(point)
                    case .edge(let i):
                        if let a = pose.point(r.corners[i % 4]), let b = pose.point(r.corners[(i + 1) % 4]) {
                            box.edgeHandles.append(OverlayScene.EdgeHandle(point: point, from: a, to: b))
                        }
                    default: break
                    }
                }
            }
            s.boxes.append(box)
        }
        s.motionPaths = currentMotionPaths()
        s.selectedKeys = Set(selectedMotionKeys.map(\.keyframeID))
        if state.showsPaths {
            for editable in editablePaths() {
                let indices = selectedVertices.filter { $0.layerID == editable.layerID && $0.property == editable.property }
                    .map { OverlayScene.VertexIndex(contour: $0.contour, vertex: $0.vertex) }
                s.paths.append(OverlayScene.DrawnPath(path: editable.compositionPath, label: editable.label, isLocked: editable.isLocked,
                                                      selected: Set(indices)))
            }
        }
        s.effectPoints = effectPoints(composition: composition).map(\.point)
        if let draft = penDraft {
            var path = draft.path
            path = BezierPath(contours: path.contours.map { contour in
                PathContour(vertices: contour.vertices.map {
                    PathVertex(draft.toComposition.apply($0.point), inTangent: draft.toComposition.applyVector($0.inTangent),
                               outTangent: draft.toComposition.applyVector($0.outTangent))
                }, isClosed: contour.isClosed)
            })
            s.penPath = path
        }
        if case .shape(let draft, _, let toTarget, _, _) = gesture, !draft.isEmpty {
            let toComposition = toTarget.inverse
            s.draftOutline = BezierPath(contours: draft.bezier.contours.map { contour in
                PathContour(vertices: contour.vertices.map {
                    PathVertex(toComposition.apply($0.point), inTangent: toComposition.applyVector($0.inTangent),
                               outTangent: toComposition.applyVector($0.outTangent))
                }, isClosed: contour.isClosed)
            })
        }
        if let ft = freeTransform { s.freeTransform = ft.box.corners }
        if let text, let pose = textPose(text.layerID) {
            let box = text.document.boxSize.map { Rect(x: 0, y: 0, width: $0.x, height: $0.y) }
            let onPath = textPathMapping(text, in: composition)
            func quads(_ rects: [Rect]) -> [[Vec2]] {
                onPath.map { mapping in rects.flatMap { mapping.quads($0) } } ?? rects.map(\.corners)
            }
            var caret: [Vec2]?
            if text.selection.isEmpty {
                let r = text.caretRect
                let top = Vec2(r.minX, r.minY), bottom = Vec2(r.minX, r.maxY)
                caret = onPath.map { m in
                    let t = m.transform(x: r.minX, line: m.lines.min { abs($0.baseline - r.maxY) < abs($1.baseline - r.maxY) }!)
                    return [t.apply(top), t.apply(bottom)]
                } ?? [top, bottom]
            }
            s.text = OverlayScene.TextOverlay(matrix: pose.projection.matrix, caret: caret, selection: quads(text.selectionRects),
                                              marked: quads(text.markedRects), box: onPath == nil ? box : nil, caretVisible: caretVisible)
        }
        return s
    }
}
