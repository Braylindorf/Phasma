// OWNER: lead (contract). The public signatures and their documented meaning are fixed. The bodies are
// stand-ins that refuse: the Lottie workstream writes the importer and exporter in `Lottie/`.
import Foundation
import PhasmaCore
import UniformTypeIdentifiers

/// What importing a Lottie animation produces: compositions ready to add to a project.
public struct LottieImport: Sendable {
    /// The animation's main composition.
    public var compositionID: UUID
    /// Every composition the animation needs: the main one and its nested compositions (Lottie's
    /// precomposition assets), with fresh ids, referring to each other by id.
    public var compositions: [Composition]
    /// Image assets the animation refers to that were found beside the file (or embedded in it and
    /// written to `mediaDirectory`).
    public var assets: [MediaAsset]
    /// One plain sentence for each thing that could not be brought across (an unsupported feature,
    /// a missing image), for the status bar.
    public var warnings: [String]

    public init(compositionID: UUID, compositions: [Composition], assets: [MediaAsset] = [], warnings: [String] = []) {
        self.compositionID = compositionID
        self.compositions = compositions
        self.assets = assets
        self.warnings = warnings
    }
}

/// Lottie (Bodymovin) animations in and out: the open JSON format After Effects animations are
/// exchanged in. Phasma's shape, mask, matte, parenting and keyframe model maps onto it closely.
public enum Lottie {
    /// The file types the importer reads: `.json` and `.lottie` (a zip holding the JSON and images).
    public static let importableExtensions = ["json", "lottie"]

    /// True when the file at `url` looks like a Lottie animation (so a `.json` that isn't one is
    /// left to other importers).
    public static func isAnimation(at url: URL) -> Bool {
        guard importableExtensions.contains(url.pathExtension.lowercased()) else { return false }
        return (try? LottieFile(url)) != nil
    }

    /// Reads a Lottie animation as compositions. Embedded images are written into `mediaDirectory`
    /// (nil = a folder beside the file). Throws a `PhasmaError` with a plain sentence when the file
    /// can't be read at all; features that can't be represented are reported in `warnings` and
    /// everything else still comes across.
    public static func importAnimation(at url: URL, mediaDirectory: URL? = nil) throws -> LottieImport {
        try LottieReader(file: LottieFile(url), mediaDirectory: mediaDirectory).read()
    }

    /// Writes a composition as a Lottie JSON file. Returns one sentence for each thing Lottie can't
    /// carry (effects other than the ones Lottie defines, expressions, footage movies), which is left
    /// out. Throws when nothing useful could be written.
    @discardableResult
    public static func export(compositionID: UUID, project: Project, to url: URL) throws -> [String] {
        guard let composition = project.composition(compositionID) else {
            throw PhasmaError("The composition to export could not be found.")
        }
        return try LottieWriter(project: project, rate: composition.frameRate).write(composition, to: url)
    }
}
