// OWNER: lead (contract). The public signatures and their documented meaning are fixed. The bodies are
// implemented by the Vector shape and text evaluators.
import Foundation
import PhasmaCore

/// A shape item with every property sampled at one moment (expressions applied). PhasmaEval builds
/// these from `ShapeItem`s; the id is kept so results can be cached per item.
public struct SampledShapeItem: Hashable, Sendable {
    public var id: UUID
    public var type: ShapeItemType
    /// By `PropertySpec.id`, complete (defaults filled in).
    public var values: [String: PropertyValue]
    /// A group's enabled children, top first.
    public var items: [SampledShapeItem]

    public init(id: UUID, type: ShapeItemType, values: [String: PropertyValue], items: [SampledShapeItem] = []) {
        self.id = id
        self.type = type
        self.values = values
        self.items = items
    }

    public func number(_ id: String) -> Double { values[id]?.number ?? type.spec(id)?.defaultValue.number ?? 0 }
    public func vec2(_ id: String) -> Vec2 { values[id]?.vec2 ?? type.spec(id)?.defaultValue.vec2 ?? .zero }
    public func color(_ id: String) -> RGBAColor { values[id]?.color ?? type.spec(id)?.defaultValue.color ?? .white }
    public func choice(_ id: String) -> Int { values[id]?.choice ?? type.spec(id)?.defaultValue.choice ?? 0 }
}

extension SampledShapeItem: ContentHashable {
    public func hash(into hasher: inout ContentHasher) {
        hasher.combine(type.rawValue)
        // Sorted, so the key doesn't depend on dictionary order.
        for id in values.keys.sorted() {
            hasher.combine(id)
            hasher.combine(values[id]!)
        }
        hasher.combine(items)
    }
}

/// A text animator with every property sampled.
public struct SampledTextAnimator: Hashable, Sendable {
    public struct Selector: Hashable, Sendable {
        public var unit: TextSelectorUnit
        public var shape: TextSelectorShape
        public var randomizeOrder: Bool
        /// By the selector kind's spec ids (`TextRangeSelector.specs(forKind:)`), complete.
        public var values: [String: PropertyValue]
        /// A `TextSelectorKind` id. Eval passes only selectors this version supports.
        public var kindID: String = TextSelectorKind.range
        /// A `TextSelectorMode` id.
        public var modeID: String = TextSelectorMode.add
        /// Sequence only: `TextSequenceOrder`, `TextSequenceResponse`, `TextSequencePolarity` ids.
        public var orderID: String = TextSequenceOrder.forward
        public var responseID: String = TextSequenceResponse.ease
        public var polarityID: String = TextSequencePolarity.reveal
        /// Sequence only: the gesture's progress 0…1 at this moment (`TextSequenceMath.progress`,
        /// already resolved from the layer's in and out points, or from the `progress` property with
        /// the manual anchor). Vector applies `unitPhase`, `response` and `weight`. 0 on other kinds.
        public var progress: Double = 0
        /// Wiggly only: the layer time in seconds the noise is read at. 0 on other kinds, and 0 when
        /// the selector cannot change with time (`wigglesPerSecond` is 0), so held frames share a key.
        public var time: Double = 0

        public init(unit: TextSelectorUnit, shape: TextSelectorShape, randomizeOrder: Bool, values: [String: PropertyValue]) {
            self.unit = unit
            self.shape = shape
            self.randomizeOrder = randomizeOrder
            self.values = values
        }
    }

    public var selectors: [Selector]
    /// Only the properties the animator carries, by `TextAnimator.specs` id.
    public var values: [String: PropertyValue]
    /// A `TextAnimatorGrouping` id.
    public var groupingID: String = TextAnimatorGrouping.character
    /// A `TextAnimatorClip` id.
    public var clipID: String = TextAnimatorClip.none

    public init(selectors: [Selector], values: [String: PropertyValue]) {
        self.selectors = selectors
        self.values = values
    }
}

/// A text layer's content at one moment.
public struct SampledText: Hashable, Sendable {
    public var document: TextDocument
    /// Enabled animators only, in order.
    public var animators: [SampledTextAnimator]
    /// A sampled mask and its text-path options, when the text follows a path.
    public var pathOptions: SampledTextPath?
    /// The contour accent's values by `TextOutlineAppearance.specs` id, complete; nil = none.
    public var outline: [String: PropertyValue]? = nil

    public init(document: TextDocument, animators: [SampledTextAnimator] = []) {
        self.init(document: document, animators: animators, pathOptions: nil)
    }

    /// Creates sampled text with an optional already sampled text path.
    public init(document: TextDocument, animators: [SampledTextAnimator] = [], pathOptions: SampledTextPath?) {
        self.document = document
        self.animators = animators
        self.pathOptions = pathOptions
    }
}

extension SampledText: ContentHashable {
    public func hash(into hasher: inout ContentHasher) {
        hasher.combine(document)
        hasher.combine(pathOptions != nil)
        if let pathOptions {
            hasher.combine(pathOptions.path)
            hasher.combine(pathOptions.firstMargin)
            hasher.combine(pathOptions.lastMargin)
            hasher.combine(pathOptions.perpendicular)
            hasher.combine(pathOptions.reversed)
            hasher.combine(pathOptions.forceAlignment)
        }
        hasher.combine(outline != nil)
        if let outline {
            for id in outline.keys.sorted() {
                hasher.combine(id)
                hasher.combine(outline[id]!)
            }
        }
        hasher.combine(animators.count)
        for animator in animators {
            hasher.combine(animator.groupingID)
            hasher.combine(animator.clipID)
            hasher.combine(animator.values.count)
            for id in animator.values.keys.sorted() {
                hasher.combine(id)
                hasher.combine(animator.values[id]!)
            }
            hasher.combine(animator.selectors.count)
            for selector in animator.selectors {
                hasher.combine(selector.unit.rawValue)
                hasher.combine(selector.shape.rawValue)
                hasher.combine(selector.randomizeOrder)
                hasher.combine(selector.kindID)
                hasher.combine(selector.modeID)
                hasher.combine(selector.orderID)
                hasher.combine(selector.responseID)
                hasher.combine(selector.polarityID)
                hasher.combine(selector.progress)
                hasher.combine(selector.time)
                hasher.combine(selector.values.count)
                for id in selector.values.keys.sorted() {
                    hasher.combine(id)
                    hasher.combine(selector.values[id]!)
                }
            }
        }
    }
}

/// Turns shape and text content into draw lists, and measures it.
public enum VectorContents {
    /// The picture of a shape layer's contents, following After Effects' drawing rules (see
    /// `ShapeItem`): painting order, which paints and path operations reach which paths, group
    /// transforms and opacity. Paths come out in layer pixels; strokes come out as filled outlines.
    public static func drawList(shapes items: [SampledShapeItem]) -> DrawList {
        drawList(shapes: items, at: .zero)
    }

    /// The rectangle a shape layer's contents cover, in layer pixels (strokes included).
    public static func bounds(shapes items: [SampledShapeItem]) -> Rect { drawList(shapes: items).bounds }

    /// The picture of a text layer: every glyph as a filled (and stroked) outline, in layer pixels,
    /// with the animators applied.
    public static func drawList(text: SampledText) -> DrawList {
        TextDrawing.draw(text)
    }

    /// Draws text with colour glyphs rasterized at this many pixels per layer pixel.
    public static func drawList(text: SampledText, rasterDensity: Double) -> DrawList {
        TextDrawing.draw(text, rasterDensity: rasterDensity)
    }

    /// The rectangle a text layer's glyphs cover, in layer pixels.
    public static func bounds(text: SampledText) -> Rect { drawList(text: text).bounds }

    /// A text layer's glyph outlines where the animators (and a text path) have put them, in layer
    /// pixels: every contour of every visible glyph, counters included, in reading order, as one
    /// path. No fills, no strokes, no blur; glyphs an animator has made fully transparent and colour
    /// glyphs (which have no outline) are left out. For effects that draw along the text
    /// (`EffectContourInput`). Body: the Contours workstream; until then it is empty.
    public static func contours(text: SampledText) -> BezierPath { TextDrawing.contours(text) }

    /// A shape layer's paths after its path operations (trim, offset, round corners, repeater…) and
    /// group transforms, before paint and stroke expansion, in layer pixels, as one path: a stroked
    /// open path gives its centre line, not its outline. Body: the Contours workstream.
    public static func contours(shapes items: [SampledShapeItem], at layerTime: MediaTime) -> BezierPath {
        shapeContours(items, at: layerTime)
    }
}

/// A text document laid out: its lines, its glyphs with their outlines and positions, and its
/// carets. One layout serves drawing, hit-testing and the caret, so they can't disagree.
public struct TextLayout: Sendable {
    public struct Glyph: Sendable {
        /// The glyph's outline in layer pixels (y down), at its laid-out position.
        public var outline: BezierPath
        /// The UTF-16 range of `TextDocument.text` this glyph draws (a ligature covers several units).
        public var range: Range<Int>
        public var style: TextStyle
        /// The line it is on, counting from 0.
        public var line: Int
        /// Where the glyph's origin sits on its baseline, and its advance width.
        public var origin: Vec2
        public var advance: Double
        /// True for a color glyph with a bitmap or color layers instead of a monochrome outline.
        public var isColorBitmap = false
        var inkBounds: Rect = .zero
        var colorGlyph: ColorGlyph?
    }

    public struct Line: Sendable {
        /// The UTF-16 range of the line's characters.
        public var range: Range<Int>
        /// The baseline's y, and the line's left and right ends, in layer pixels.
        public var baseline: Double
        public var minX: Double
        public var maxX: Double
        public var ascent: Double
        public var descent: Double
    }

    public var glyphs: [Glyph]
    public var lines: [Line]
    /// The rectangle holding every line's typographic box (ascent to descent, start to end).
    public var bounds: Rect
    /// Requested font names that were unavailable when this document was shaped.
    public internal(set) var missingFonts: Set<String>
    var clusters: [EditingCluster]
    var carets: [[EditingCaret]]
    var units: [TextUnit]
    var words: [Range<Int>]
    var length: Int

    init(glyphs: [Glyph], lines: [Line], bounds: Rect, missingFonts: Set<String>,
         clusters: [EditingCluster], carets: [[EditingCaret]], units: [TextUnit], words: [Range<Int>], length: Int) {
        self.glyphs = glyphs
        self.lines = lines
        self.bounds = bounds
        self.missingFonts = missingFonts
        self.clusters = clusters
        self.carets = carets
        self.units = units
        self.words = words
        self.length = length
    }

    /// Lays `document` out: point text breaks only at returns and aligns each line about x = 0 by
    /// its justification; box text wraps inside `boxSize` with its top-left corner at (0, 0).
    public init(_ document: TextDocument) {
        self = TextShaper(document).layout()
    }
}
