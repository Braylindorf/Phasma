// OWNER: Viewer workstream. What the viewer exposes on the session for the Shell's toolbar, menus and
// panels: view options, guides, the shape tools' fill and stroke, the text being edited, and the
// "pick a point in the viewer" mode. Everything here changes rarely (per click, not per mouse move),
// so SwiftUI panels may observe it.
import Foundation
import Observation
import PhasmaCore

/// A guide line across the composition.
public struct ViewerGuide: Hashable, Sendable, Identifiable {
    public enum Axis: Hashable, Sendable { case horizontal, vertical }
    public var id = UUID()
    public var axis: Axis
    /// Composition pixels: y for a horizontal guide, x for a vertical one.
    public var position: Double

    public init(id: UUID = UUID(), axis: Axis, position: Double) {
        self.id = id
        self.axis = axis
        self.position = position
    }

    /// The composition's saved guide as the viewer draws it.
    public init(_ guide: CompositionGuide) {
        self.init(id: guide.id, axis: guide.orientation == .horizontal ? .horizontal : .vertical, position: guide.position)
    }

    /// The guide as the composition saves it.
    public var saved: CompositionGuide {
        CompositionGuide(id: id, orientation: axis == .horizontal ? .horizontal : .vertical, position: position)
    }
}

/// The text layer being edited in place, for the Character and Paragraph panels.
public struct ViewerTextEditing: Hashable, Sendable {
    public var layerID: UUID
    /// The selected UTF-16 range of the layer's text (empty = the caret).
    public var selectedRange: Range<Int>

    public init(layerID: UUID, selectedRange: Range<Int>) {
        self.layerID = layerID
        self.selectedRange = selectedRange
    }
}

/// What a shape tool drag will make, for the toolbar's "mask / shape" control.
public enum ShapeToolTarget: Hashable, Sendable {
    /// A mask on this layer.
    case mask(layerID: UUID)
    /// A new group in this shape layer.
    case shapeGroup(layerID: UUID)
    /// A new shape layer.
    case newShapeLayer
}

/// Someone (the Effect Controls panel's point picker) waiting for a point clicked in the viewer.
@MainActor
public protocol ViewerPointPicking: AnyObject {
    /// Called with the clicked point in the given layer's pixels. The picker writes the value itself.
    func viewer(didPick point: Vec2, inLayer layerID: UUID)
    func viewerDidCancelPicking()
}

/// A request to pick a point for one layer.
public struct ViewerPointPickRequest {
    public var layerID: UUID
    public weak var picker: (any ViewerPointPicking)?

    public init(layerID: UUID, picker: any ViewerPointPicking) {
        self.layerID = layerID
        self.picker = picker
    }
}

/// The viewer's options and transient editing state for one session.
@MainActor
@Observable
public final class ViewerState {
    // MARK: View options (the footer's toggles and the View menu)
    public var showsTransparencyGrid = false
    public var showsSafeMargins = false
    public var showsCenterCross = false
    public var showsRuleOfThirds = false
    public var showsGrid = false
    public var showsGuides = true
    public var showsRulers = false
    /// Layer controls: every overlay (boxes, handles, paths). Off shows the bare picture.
    public var showsLayerControls = true
    /// Mask and shape paths of selected layers.
    public var showsPaths = true
    public var locksGuides = false
    /// The proportional grid's spacing in composition pixels and its subdivisions.
    public var gridSpacing: Double = 100
    public var gridSubdivisions = 4

    // MARK: Guides: saved with each composition (`Composition.guides`), changed as undoable edits

    /// The session whose compositions hold the guides.
    @ObservationIgnored weak var session: EditorSession?

    public func guides(in compositionID: UUID?) -> [ViewerGuide] {
        guard let compositionID, let composition = session?.project.composition(compositionID) else { return [] }
        return composition.guides.map(ViewerGuide.init)
    }

    /// Replaces a composition's guides as one undoable step.
    public func setGuides(_ list: [ViewerGuide], in compositionID: UUID, actionName: String = "Change Guides") {
        session?.edit(actionName) { $0.updateComposition(compositionID) { $0.guides = list.map(\.saved) } }
    }

    /// View ▸ Clear Guides, as one undoable step.
    public func clearGuides(in compositionID: UUID?) {
        guard let compositionID, !guides(in: compositionID).isEmpty else { return }
        setGuides([], in: compositionID, actionName: "Clear Guides")
    }

    // MARK: Shape tools
    /// The toolbar's fill and stroke for new shapes (nil = none).
    public var shapeFill: RGBAColor? = RGBAColor(red: 0.85, green: 0.2, blue: 0.2)
    public var shapeStroke: RGBAColor? = nil
    public var shapeStrokeWidth: Double = 2
    /// The toolbar's mask / shape choice for the shape and pen tools.
    public var shapeToolMode: ShapeToolMode = .automatic
    /// Polystars made by the tools start with this many points (arrow keys change it while dragging).
    public var polystarPoints = 5

    // MARK: Editing state other panels follow
    /// The text being edited in place, or nil.
    public internal(set) var textEditing: ViewerTextEditing?
    /// A pending point pick, or nil.
    public internal(set) var pointPick: ViewerPointPickRequest?

    /// Starts "pick a point in the viewer": the next click on the picture reports a point in
    /// `layerID`'s pixels to `picker`. Escape or another tool cancels.
    public func beginPickingPoint(for layerID: UUID, picker: any ViewerPointPicking) {
        if let old = pointPick?.picker, old !== picker { old.viewerDidCancelPicking() }
        pointPick = ViewerPointPickRequest(layerID: layerID, picker: picker)
    }

    /// Ends a pending pick without a point; the picker hears `viewerDidCancelPicking`.
    public func cancelPickingPoint() {
        let old = pointPick?.picker
        pointPick = nil
        old?.viewerDidCancelPicking()
    }

    /// Changes the text being edited in place — for the Character and Paragraph panels, which apply
    /// to the edited layer (and its selected range) while editing. `body` gets the document and the
    /// selected UTF-16 range; the change shows at once and is committed with the typing.
    /// Returns false when nothing is being edited.
    @discardableResult
    public func updateEditedText(_ body: (inout TextDocument, Range<Int>) -> Void) -> Bool {
        guard textEditing != nil, let controller = activeViewer?.controller.textController else { return false }
        controller.update(body)
        return true
    }

    /// Viewer commands the Shell's menus can send (set by the viewer that is showing).
    @ObservationIgnored public weak var activeViewer: CompositionViewerView?

    init() {}
}

extension ViewerPointPickRequest: Equatable {
    public static func == (a: Self, b: Self) -> Bool { a.layerID == b.layerID && a.picker === b.picker }
}

@MainActor
private let viewerStates = NSMapTable<EditorSession, ViewerState>.weakToStrongObjects()

extension EditorSession {
    /// The composition viewer's options and editing state for this session.
    public var viewerState: ViewerState {
        if let existing = viewerStates.object(forKey: self) { return existing }
        let created = ViewerState()
        created.session = self
        viewerStates.setObject(created, forKey: self)
        return created
    }

    /// The text layer being edited in place and its selected range (Character and Paragraph panels).
    public var textEditing: ViewerTextEditing? { viewerState.textEditing }

    /// What a shape tool drag makes right now: a mask on the selected layer, a group in the selected
    /// shape layer, or a new shape layer.
    public var shapeToolTarget: ShapeToolTarget {
        ShapeTools.target(for: self)
    }
}
