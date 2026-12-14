// OWNER: lead (contract). The Core workstream owns the bodies of `ChangeSet.init(from:to:)` and
// `Project.validate()`.
import Foundation

/// What an edit touched, derived by comparing the project before and after it — so no editing
/// operation can forget to report something.
///
/// A change set only **narrows** work: it says which compositions and which stretches of time may
/// show something different, so the preview knows which cached frames to check first. It never
/// decides that a cached frame is still good; content keys do.
public struct ChangeSet: Hashable, Sendable {
    /// One composition's damage.
    public struct CompositionChange: Hashable, Sendable {
        /// Layers added, removed or changed in any way.
        public var layerIDs: Set<UUID>
        /// The properties whose keyframes, value or expression changed, by layer.
        public var properties: Set<PropertyAddress>
        /// The stretches of this composition's time whose picture or sound may differ. Nil = unknown:
        /// treat the whole composition as changed.
        public var timeRanges: [TimeRange]?
        /// True when layers were added, removed, reordered, re-parented or re-matted, or the
        /// composition's own settings changed.
        public var isStructural: Bool

        public init(layerIDs: Set<UUID> = [], properties: Set<PropertyAddress> = [], timeRanges: [TimeRange]? = nil, isStructural: Bool = false) {
            self.layerIDs = layerIDs
            self.properties = properties
            self.timeRanges = timeRanges
            self.isStructural = isStructural
        }
    }

    /// By composition id. A composition that shows a changed composition is listed too.
    public var compositions: [UUID: CompositionChange]
    /// Assets added, removed or re-interpreted.
    public var assetIDs: Set<UUID>
    /// True when the change set could not be narrowed: everything may have changed.
    public var isEverything: Bool

    public init(compositions: [UUID: CompositionChange] = [:], assetIDs: Set<UUID> = [], isEverything: Bool = false) {
        self.compositions = compositions
        self.assetIDs = assetIDs
        self.isEverything = isEverything
    }

    public static let nothing = ChangeSet()
    public static let everything = ChangeSet(isEverything: true)

    public var isEmpty: Bool { !isEverything && compositions.isEmpty && assetIDs.isEmpty }

    /// True when `compositionID`'s picture at `time` may have changed.
    public func mayAffect(_ compositionID: UUID, at time: MediaTime) -> Bool {
        if isEverything { return true }
        guard let change = compositions[compositionID] else { return false }
        guard let ranges = change.timeRanges else { return true }
        return ranges.contains { $0.contains(time) }
    }

    /// The difference between two versions of a project.
    ///
    /// For a keyframe that changed, the affected time is from the keyframe before it to the keyframe
    /// after it (both the old and the new neighbours), extended to the layer's in or out point when it
    /// is the first or last key; a constant value or an expression that changed affects the layer's
    /// whole range. A change inside a nested composition is carried up into every composition that
    /// shows it, mapped through the nesting layer's timing; where the mapping isn't simple (time
    /// remapping, expressions that read other times) the range is unknown (nil).
    public init(from old: Project, to new: Project) {
        self = ProjectDifference(old: old, new: new).changes()
    }
}

/// Something wrong with a document: a broken reference, a loop, a value out of range.
public struct ValidationIssue: Hashable, Sendable {
    public enum Severity: String, Sendable {
        /// The document can't be used as it is (a loop, a duplicate id): the edit is refused.
        case error
        /// The document works but something will be missing (an offline file, an unknown effect).
        case warning
    }

    public var severity: Severity
    public var compositionID: UUID?
    public var layerID: UUID?
    /// One plain sentence.
    public var message: String

    public init(_ severity: Severity, compositionID: UUID? = nil, layerID: UUID? = nil, _ message: String) {
        self.severity = severity
        self.compositionID = compositionID
        self.layerID = layerID
        self.message = message
    }
}

extension Project {
    /// Checks the rules every document must keep. `EditorSession` runs this on every commit and
    /// refuses an edit that produces an error; opening a file repairs what it safely can and reports the rest.
    ///
    /// Errors: duplicate ids (compositions, layers in a composition, masks/effects/keyframes in a
    /// layer); a parent loop; a matte or parent naming a layer not in the composition; a composition
    /// that contains itself; a non-positive size, frame rate or duration; `inPoint ≥ outPoint`; a zero
    /// or non-finite stretch; keyframes out of order or sharing a time; non-finite numbers.
    /// Warnings: a footage layer whose asset isn't in the project; a nested layer whose composition
    /// isn't; an effect that isn't in `EffectCatalog`.
    public func validate() -> [ValidationIssue] {
        DocumentValidation(project: self).issues()
    }
}
