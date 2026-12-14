// OWNER: Viewer. Helpers the viewer's tools use on top of Core and PhasmaVector: a keyframe value setter,
// path hits with their distance, corner-preserving vertex insertion, and text carets that take a style
// so an empty line still has a caret. (This began as the viewer's Round 1 stand-ins; the parts Core and
// Vector now provide were replaced by theirs at the merge.)
import CoreText
import Foundation
import PhasmaCore
import PhasmaVector
import simd

// MARK: - Core (W1-core.md signatures)

extension Composition {
    /// Sets one keyframe's value (moving a motion-path key in space). Part of W1's keyframe editing.
    mutating func setKeyframeValue(_ key: KeyframeLocator, to value: PropertyValue) {
        updateLayer(key.layerID) { layer in
            layer.updateProperty(at: key.path) { property in
                guard let k = property.keyframes.firstIndex(where: { $0.id == key.keyframeID }),
                      property.keyframes[k].value.kind == value.kind else { return }
                property.keyframes[k].value = value
            }
        }
    }
}

// MARK: - Path kernel: PhasmaVector's nearest point and vertex insertion, with a hit's distance and
// After Effects' corner vertex on a straight segment.

/// A point on a cubic segment (Bernstein form), for a vertex added on a straight segment.
nonisolated enum Cubic {
    static func point(_ s: (p0: Vec2, p1: Vec2, p2: Vec2, p3: Vec2), _ t: Double) -> Vec2 {
        let m = 1 - t
        return s.p0 * (m * m * m) + s.p1 * (3 * m * m * t) + s.p2 * (3 * m * t * t) + s.p3 * (t * t * t)
    }
}

nonisolated struct PathHit: Hashable {
    var contour: Int
    var segment: Int
    var t: Double
    var point: Vec2
    var distance: Double
}

nonisolated extension BezierPath {
    /// The point of the path's curves nearest to `p`, with its distance (PhasmaVector's
    /// `nearestPoint(to:)` plus the distance the tools compare against their slop).
    func nearestHit(to p: Vec2) -> PathHit? {
        guard let location = nearestPoint(to: p) else { return nil }
        return PathHit(contour: location.contour, segment: location.segment, t: location.parameter, point: location.point,
                       distance: simd_length(location.point - p))
    }

    /// Inserts a vertex at parameter `t` of `segment` without changing the shape (PhasmaVector's
    /// `insertingVertex`). Returns the new vertex's index.
    @discardableResult
    mutating func insertVertex(contour c: Int, segment s: Int, at t: Double) -> Int {
        let (p0, p1, p2, p3) = contours[c].segment(s)
        if p1 == p0, p2 == p3 {
            // A straight segment gets a corner vertex and its neighbours stay corners, as After
            // Effects does: the kernel's split would give all three collinear handles.
            contours[c].vertices.insert(PathVertex(Cubic.point((p0, p1, p2, p3), t)), at: s + 1)
        } else {
            self = insertingVertex(contour: c, segment: s, at: t)
        }
        return s + 1
    }
}

// MARK: - Text layout: what the editor needs beyond PhasmaVector's caret, hit-testing, words, lines and
// selection rectangles (which it uses): the visual line of an index, and an empty text's caret.

nonisolated extension TextLayout {
    /// The line an index belongs to: a soft-wrapped line's end is the next line's start.
    func lineIndex(containing index: Int) -> Int? {
        guard !lines.isEmpty else { return nil }
        for (i, line) in lines.enumerated() {
            if index < line.range.lowerBound { return max(i - 1, 0) }
            if index < line.range.upperBound { return i }
            if index == line.range.upperBound {
                let next = i + 1 < lines.count ? lines[i + 1] : nil
                if let next, next.range.lowerBound == index { continue }
                return i
            }
        }
        return lines.count - 1
    }

    /// The caret at UTF-16 `index` in layer pixels, from PhasmaVector's `TextLayout.caretRect(at:)`;
    /// `style` sizes it on an empty text, which has no line to measure.
    func caret(at index: Int, style: TextStyle) -> Rect {
        guard !lines.isEmpty else {
            let (ascent, descent) = Self.metrics(style)
            return Rect(x: 0, y: -ascent, width: 0, height: ascent + descent)
        }
        var rect = caretRect(at: index)
        rect.width = 0
        return rect
    }

    static func metrics(_ style: TextStyle) -> (ascent: Double, descent: Double) {
        let font = CTFontCreateWithName(style.fontName as CFString, CGFloat(max(style.fontSize, 1)), nil)
        return (Double(CTFontGetAscent(font)), Double(CTFontGetDescent(font)))
    }
}

/// Caret movement by grapheme and by word in UTF-16 units (the arrow keys; PhasmaVector gives whole
/// words and lines).
nonisolated enum TextBoundaries {
    /// The previous / next grapheme boundary.
    static func previous(_ text: String, _ index: Int) -> Int {
        let ns = text as NSString
        guard index > 0, ns.length > 0 else { return 0 }
        return ns.rangeOfComposedCharacterSequence(at: min(index, ns.length) - 1).location
    }

    static func next(_ text: String, _ index: Int) -> Int {
        let ns = text as NSString
        guard index < ns.length else { return ns.length }
        let r = ns.rangeOfComposedCharacterSequence(at: max(index, 0))
        return r.location + r.length
    }

    static func previousWord(_ text: String, _ index: Int) -> Int {
        let ns = text as NSString
        var i = min(index, ns.length)
        while i > 0, Self.isSpace(ns.character(at: i - 1)) { i -= 1 }
        guard i > 0 else { return 0 }
        return wordRange(in: text, at: i - 1).lowerBound
    }

    static func nextWord(_ text: String, _ index: Int) -> Int {
        let ns = text as NSString
        var i = max(index, 0)
        while i < ns.length, Self.isSpace(ns.character(at: i)) { i += 1 }
        guard i < ns.length else { return ns.length }
        return max(wordRange(in: text, at: i).upperBound, i + 1)
    }

    /// The word holding `index` (for word-by-word caret movement, where there may be no layout yet).
    private static func wordRange(in text: String, at index: Int) -> Range<Int> {
        let ns = text as NSString
        guard ns.length > 0 else { return 0..<0 }
        let i = min(max(index, 0), ns.length)
        var found: Range<Int>?
        ns.enumerateSubstrings(in: NSRange(location: 0, length: ns.length), options: [.byWords, .substringNotRequired]) { _, range, _, stop in
            if i >= range.location && i <= range.location + range.length {
                found = range.location..<(range.location + range.length)
                stop.pointee = true
            }
        }
        if let found { return found }
        let c = ns.rangeOfComposedCharacterSequence(at: min(i, ns.length - 1))
        return c.location..<(c.location + c.length)
    }

    private static func isSpace(_ c: unichar) -> Bool { c == 32 || c == 9 || c == 10 || c == 13 || c == 0xA0 }
}

/// What the composition viewer did while following the session — exclusive counts and main-thread
/// time for the bench (B2's) and the tests, so a gesture's cost can't regress silently. Nothing here
/// is shared with another panel's numbers: the timeline and the session observer keep their own.
public struct ViewerActivity: Hashable, Sendable {
    /// Session changes followed (one per edit, undo, redo and drag step).
    public var changes = 0
    /// Overlay scenes built (`ViewerController.refresh`).
    public var overlayBuilds = 0
    /// Scenes that differed from the one shown and were handed to the overlay view to draw.
    public var overlayRedraws = 0
    /// Changes that couldn't have moved anything the overlay draws: no scene was built for them.
    public var skippedChanges = 0
    /// Assignments to the picture view's settings that ask it for a Metal frame (background, size).
    public var pictureRequests = 0
    /// Main-thread time spent following changes (building scenes included).
    public var changeTime: Duration = .zero

    public init() {}
}
