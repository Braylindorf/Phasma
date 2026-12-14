// OWNER: Viewer workstream. Everything the overlay draws, as one value computed outside drawing
// (AppKit redraws a view whose `draw` reads observable state, and the session changes on every drag)
// and compared, so an update that changes nothing draws nothing.
import Foundation
import PhasmaCore
import simd

struct OverlayScene: Equatable {
    struct LayerBox: Equatable {
        var id: UUID
        var label: LabelColor
        /// The content's drawn outline in composition pixels, clockwise from the top-left: four
        /// corners, or 3 to 5 points for a 3D layer the camera's near plane cuts.
        var corners: [Vec2]
        var anchor: Vec2
        var isNull: Bool
        var showsHandles: Bool
        /// Where the scale handles are drawn (through the layer's projection, so on a tilted layer the
        /// edge handles sit on the edges' true midpoints): corners first, then edges.
        var cornerHandles: [Vec2] = []
        var edgeHandles: [EdgeHandle] = []
    }

    /// An edge's handle and the corners it sits between (it is drawn only when the edge is long enough
    /// on screen to tell it from them).
    struct EdgeHandle: Equatable {
        var point: Vec2
        var from: Vec2
        var to: Vec2
    }

    struct DrawnPath: Equatable {
        var path: BezierPath
        var label: LabelColor
        var isLocked: Bool
        /// Vertex indices (contour, vertex) that are selected, so their tangents show.
        var selected: Set<VertexIndex>
    }

    struct VertexIndex: Hashable { var contour: Int; var vertex: Int }

    struct TextOverlay: Equatable {
        /// Layer pixels → composition pixels as the layer is drawn (its projection's matrix: the world
        /// transform for a 2D layer, camera × world for a 3D one; points divide by w).
        var matrix: Matrix4

        /// Where a point of the text's plane is drawn (nil behind the camera).
        func point(_ p: Vec2) -> Vec2? {
            let h = matrix.simd * SIMD4(p.x, p.y, 0, 1)
            guard h.w > 1e-9 else { return nil }
            return Vec2(h.x / h.w, h.y / h.w)
        }
        /// The caret as a segment, top then bottom, in layer pixels (bent onto the path for text on one).
        var caret: [Vec2]?
        /// Selection and marked text as quads in layer pixels (many thin ones along a path).
        var selection: [[Vec2]]
        var marked: [[Vec2]]
        /// Box text: the box in layer pixels.
        var box: Rect?
        var caretVisible: Bool
    }

    var mapping = ViewMapping(origin: .zero, scale: 1)
    var compositionSize = PixelSize(width: 0, height: 0)
    var backingScale: CGFloat = 2

    var boxes: [LayerBox] = []
    /// Nulls that aren't selected still show their outline.
    var nulls: [[Vec2]] = []
    var motionPaths: [MotionPath] = []
    var selectedKeys: Set<UUID> = []
    var paths: [DrawnPath] = []
    var effectPoints: [Vec2] = []
    var snapLines: [SnapLine] = []
    var guides: [ViewerGuide] = []
    var guidesLocked = false
    /// Grid spacing and subdivisions in composition pixels, when on.
    var grid: (spacing: Double, subdivisions: Int)?
    var pixelGrid = false
    var marquee: Rect?
    /// The pen's path in progress (composition pixels) and whether the pointer would close it.
    var penPath: BezierPath?
    /// The outline of a shape being drawn (composition pixels).
    var draftOutline: BezierPath?
    var freeTransform: [Vec2]?
    var text: TextOverlay?
    /// A dashed outline for the drop or pick target.
    var pickLayer: [Vec2]?
    /// The tracker's region while it is placed: its outline and handles (corners, then edge middles),
    /// in composition pixels through the tracked layer's projection.
    var trackRegion: TrackRegion?
    /// The analysed path over the tracked layer, and the point at the playhead.
    var trackPath: [Vec2] = []
    var trackPoint: Vec2?

    struct TrackRegion: Equatable {
        var outline: [Vec2]
        var handles: [Vec2]
    }

    static func == (a: OverlayScene, b: OverlayScene) -> Bool {
        a.mapping == b.mapping && a.compositionSize == b.compositionSize && a.backingScale == b.backingScale && a.boxes == b.boxes
            && a.nulls == b.nulls && a.motionPaths == b.motionPaths && a.selectedKeys == b.selectedKeys && a.paths == b.paths
            && a.effectPoints == b.effectPoints && a.snapLines == b.snapLines && a.guides == b.guides && a.guidesLocked == b.guidesLocked
            && a.grid?.spacing == b.grid?.spacing && a.grid?.subdivisions == b.grid?.subdivisions && a.pixelGrid == b.pixelGrid
            && a.marquee == b.marquee && a.penPath == b.penPath && a.draftOutline == b.draftOutline && a.freeTransform == b.freeTransform && a.text == b.text
            && a.pickLayer == b.pickLayer && a.trackRegion == b.trackRegion && a.trackPath == b.trackPath && a.trackPoint == b.trackPoint
    }
}
