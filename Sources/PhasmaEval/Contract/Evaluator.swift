// OWNER: lead (contract). The public signatures and their documented meaning are fixed.
import Foundation
import PhasmaCore
import PhasmaExpressions

/// Turns the document into things that can be drawn and heard: samples every property at a time
/// (keyframes, then expressions), resolves parenting, timing, mattes and nesting, and produces frame
/// plans, audio plans and the values the interface shows.
///
/// One evaluator is bound to one immutable `Project` value. Make a new one when the project changes
/// (it is cheap: compiled expressions and other reusable work live in a shared cache keyed by
/// content). Every method is pure and safe to call from any thread, many at once.
public final class Evaluator: Sendable {
    public let project: Project
    let index: ProjectIndex
    let mediaVersions: [URL: ContentKey]
    let usesProxies: Bool
    let preparedVectors = SharedLookup<VectorLayerAddress, PreparedVector?>(capacity: 4096)

    public init(project: Project) {
        self.project = project
        self.index = ProjectIndex(project)
        self.mediaVersions = [:]
        self.usesProxies = false
    }

    /// Binds file versions collected by the media layer to this immutable project snapshot.
    /// Keys are the original or proxy URLs from the assets. Set `usesProxies` to the same choice as
    /// the preview media reader. Final plans always use original media. This initializer performs no I/O.
    public init(project: Project, mediaVersions: [URL: ContentKey], usesProxies: Bool = false) {
        self.project = project
        self.mediaVersions = mediaVersions
        self.usesProxies = usesProxies
        self.index = ProjectIndex(project)
    }

    // MARK: Frames

    /// The plan for one frame of a composition, or nil when the project has no such composition.
    ///
    /// Which layers are in the plan: those that draw at `request.time` (in range, eye on, solo
    /// honoured, with a picture; guide layers only when `intent` isn't `.final` and only in the
    /// composition being viewed, not in nested ones), plus every layer something reads (a matte
    /// provider, an effect's layer input) with `drawsInStack` false when it doesn't draw itself.
    /// Layers are bottom first. Expression and media problems are reported in `diagnostics`; the
    /// plan is still usable (the property shows its keyframed value, the layer is left out).
    public func plan(_ compositionID: UUID, _ request: RenderRequest) -> FramePlan? {
        guard let composition = index.compositions[compositionID] else { return nil }
        let context = Evaluation(self)
        return context.frame(composition, request)
    }

    // MARK: Values (for the interface and for expressions)

    /// The value a property shows at composition time `time`, with its expression applied. Nil when
    /// there is no such property.
    public func value(of address: PropertyAddress, at time: MediaTime) -> PropertyValue? {
        let context = Evaluation(self)
        guard let (layer, property) = context.property(address) else { return nil }
        return context.sample(property, path: address.path, layer: layer, in: address.compositionID, at: time)
    }

    /// The error a property's expression produces at `time`, or nil when it has none or it runs.
    public func expressionError(for address: PropertyAddress, at time: MediaTime) -> ExpressionError? {
        let context = Evaluation(self)
        guard let (layer, property) = context.property(address) else { return nil }
        do {
            _ = try context.evaluate(property, address: address, layer: layer, at: time)
            return nil
        } catch {
            return error
        }
    }

    /// Layer pixels → composition pixels at composition time `time`: the layer's transform and every
    /// ancestor's, with expressions applied. Identity when there is no such layer.
    public func worldMatrix(of layerID: UUID, in compositionID: UUID, at time: MediaTime) -> Matrix4 {
        Evaluation(self).matrix(layerID, in: compositionID, at: time)
    }

    /// The rectangle of a layer's own content in its own pixel space at `time`: the picture's size
    /// for footage, solids and nested compositions; the drawn bounds for shapes and text; 100 × 100
    /// for a null. What the selection box in the viewer outlines.
    public func contentBounds(of layerID: UUID, in compositionID: UUID, at time: MediaTime) -> Rect {
        let context = Evaluation(self)
        guard let composition = index.compositions[compositionID], let layer = index.layer(layerID, in: composition) else { return .zero }
        return context.bounds(of: layer, in: composition, at: time)
    }

    // MARK: Sound

    /// The sound of a composition, flattened through nested compositions: every audible layer's span
    /// with its timing and level envelope. Honours the speaker and solo switches and layer in/out points.
    public func audioPlan(for compositionID: UUID) -> AudioPlan {
        guard let composition = index.compositions[compositionID] else { return .silence }
        return AudioPlanner(evaluation: Evaluation(self)).plan(composition)
    }
}
