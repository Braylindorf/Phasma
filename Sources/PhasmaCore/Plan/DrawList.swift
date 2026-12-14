// OWNER: lead (contract). PhasmaVector produces draw lists; PhasmaRender rasterises them.
import CoreGraphics
import Foundation

/// What fills a path.
public enum Paint: Hashable, Sendable {
    case solid(RGBAColor)
    /// Colours along the line from `start` to `end`, in the same space as the path.
    case linearGradient(Gradient, start: Vec2, end: Vec2)
    /// Colours by distance from `center`: the first stop at the centre, the last at `radius`.
    case radialGradient(Gradient, center: Vec2, radius: Double)
    /// A radial gradient seen through a transform that isn't a uniform scale (a skewed or unevenly
    /// scaled group): the first stop at `center`, the last on the ellipse whose conjugate radii are
    /// `xAxis` and `yAxis` (vectors from the centre). With perpendicular axes of equal length it is
    /// `radialGradient`.
    case ellipticalGradient(Gradient, center: Vec2, xAxis: Vec2, yAxis: Vec2)
}

/// A bitmap in a draw list: a colour glyph (emoji), which has no outline to fill.
public struct DrawImage: Hashable, @unchecked Sendable {
    /// Premultiplied, sRGB. Immutable.
    public var image: CGImage
    /// Where the bitmap sits, in layer pixels (y down), before `transform`.
    public var rect: Rect
    /// Applied to `rect`'s corners (an animator's position, scale, rotation and skew for this glyph).
    public var transform: Matrix4
    /// 0…1.
    public var opacity: Double

    public init(image: CGImage, rect: Rect, transform: Matrix4 = .identity, opacity: Double = 1) {
        self.image = image
        self.rect = rect
        self.transform = transform
        self.opacity = opacity
    }
}

/// One filled path. Strokes arrive already turned into outlines, so the renderer only ever fills.
public struct DrawFill: Hashable, Sendable {
    /// In the layer's pixel space (every group transform already applied).
    public var path: BezierPath
    public var fillRule: FillRule
    public var paint: Paint
    /// 0…1.
    public var opacity: Double
    public var blendMode: BlendMode

    public init(path: BezierPath, fillRule: FillRule = .nonZero, paint: Paint, opacity: Double = 1, blendMode: BlendMode = .normal) {
        self.path = path
        self.fillRule = fillRule
        self.paint = paint
        self.opacity = opacity
        self.blendMode = blendMode
    }
}

/// One thing to draw.
public indirect enum DrawNode: Hashable, Sendable {
    case fill(DrawFill)
    /// Children drawn together into their own picture first, then that picture drawn with `opacity`
    /// (0…1) and `blendMode` — so a half-transparent group doesn't show its children through each other.
    /// A group at opacity 1 with normal blending may be drawn straight through.
    case group(opacity: Double, blendMode: BlendMode, children: [DrawNode])
    /// A bitmap drawn in place (a colour glyph).
    case image(DrawImage)
    /// Children drawn together into their own picture, which is then blurred by a Gaussian of these
    /// standard deviations in layer pixels (x, y) and drawn (a text animator's per-character blur).
    case blurred(radius: Vec2, children: [DrawNode])
    /// Children drawn together into their own picture, which is then cut to `rect` (layer pixels,
    /// axis-aligned; a pixel the rectangle's edge crosses keeps the fraction of it inside) and drawn.
    /// A text animator's stationary line clip (`TextAnimatorClip.originalLine`): the rectangle stays
    /// where the line rests while the glyphs inside move.
    case clipped(rect: Rect, children: [DrawNode])
}

/// The vector picture of a shape or text layer at one moment: nodes in painting order (the first is
/// drawn first, furthest back), in the layer's pixel space, resolution-independent. The renderer
/// rasterises it at whatever scale the frame needs.
public struct DrawList: Hashable, Sendable {
    public var nodes: [DrawNode]
    /// A rectangle holding everything the list draws, in layer pixels.
    public var bounds: Rect

    public init(nodes: [DrawNode] = [], bounds: Rect = .zero) {
        self.nodes = nodes
        self.bounds = bounds
    }

    public static let empty = DrawList()

    public var isEmpty: Bool { nodes.isEmpty }

    /// Every fill in painting order, with group opacity multiplied in (groups flattened: correct
    /// when no group's children overlap, and a reasonable draft otherwise).
    public var flattenedFills: [DrawFill] {
        var result: [DrawFill] = []
        func visit(_ nodes: [DrawNode], opacity: Double) {
            for node in nodes {
                switch node {
                case .fill(var fill):
                    fill.opacity *= opacity
                    result.append(fill)
                case .group(let groupOpacity, _, let children):
                    visit(children, opacity: opacity * groupOpacity)
                case .blurred(_, let children), .clipped(_, let children):
                    visit(children, opacity: opacity)
                case .image:
                    break
                }
            }
        }
        visit(nodes, opacity: 1)
        return result
    }
}

/// A shape or text layer's picture as the frame plan carries it: its key, its bounds, and a way to
/// get the draw list. The renderer calls `drawList` only when it has no cached picture for `key`.
public struct VectorContent: Sendable {
    /// Computed from the sampled values the draw list is built from (so it is known without building it).
    public var key: ContentKey
    /// Where the content has pixels, in layer space.
    public var bounds: Rect
    /// Builds the draw list. Pure and safe to call from any thread; bound to immutable sampled inputs.
    public var drawList: @Sendable () -> DrawList

    public init(key: ContentKey, bounds: Rect, drawList: @escaping @Sendable () -> DrawList) {
        self.key = key
        self.bounds = bounds
        self.drawList = drawList
    }
}
