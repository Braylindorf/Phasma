// OWNER: lead (contract). The public signatures and their documented meaning are fixed. The bodies are
// stand-ins that refuse: the SVG workstream writes the importer in `SVG/`.
import Foundation
import PhasmaCore

/// What importing an SVG file produces: compositions of ordinary, editable shape layers.
public struct SVGImport: Sendable {
    /// The artwork's main composition: the SVG's viewport in pixels (its `width`/`height`, or its
    /// `viewBox` when it has no size), `preserveAspectRatio` applied.
    public var compositionID: UUID
    /// The main composition and any nested ones the artwork needed (a group whose opacity or clip
    /// must apply to overlapping children as a whole), with fresh ids, referring to each other by id.
    public var compositions: [Composition]
    /// One plain sentence for each thing that could not be brought across (text, filters, images,
    /// patterns, an external reference), naming the element, for the status bar. Deduplicated.
    public var warnings: [String]

    public init(compositionID: UUID, compositions: [Composition], warnings: [String] = []) {
        self.compositionID = compositionID
        self.compositions = compositions
        self.warnings = warnings
    }
}

/// SVG artwork in: a designer's logo or illustration becomes shape layers that can be edited and
/// animated like any others. No SVG runtime: once imported, nothing remembers it was an SVG.
public enum SVG {
    public static let importableExtensions = ["svg"]

    /// True when the file at `url` is an SVG document.
    public static func isArtwork(at url: URL) -> Bool {
        importableExtensions.contains(url.pathExtension.lowercased()) && SVGImporter.looksLikeSVG(url)
    }

    /// Reads an SVG as compositions lasting `duration` at `frameRate`. Each top-level element or
    /// group becomes a shape layer (named from its `id` or `<title>`), top-first in the same paint
    /// order; paths, basic shapes, compound contours and fill rules, nested groups and transforms,
    /// fills, strokes, linear and radial gradients, opacity and inherited presentation attributes
    /// come across as Phasma's own shape items. Throws a `PhasmaError` with a plain sentence when the
    /// file isn't SVG or can't be read; what can't be represented is reported in `warnings` and the
    /// rest still imports. Only definitions inside the file are used, and reference depth and path
    /// size are bounded, so a hostile file can't make the importer run away.
    public static func importArtwork(at url: URL, frameRate: FrameRate = .fps30,
                                     duration: MediaTime = MediaTime(seconds: 10)) throws -> SVGImport {
        try SVGImporter.read(url, frameRate: frameRate, duration: duration)
    }
}
