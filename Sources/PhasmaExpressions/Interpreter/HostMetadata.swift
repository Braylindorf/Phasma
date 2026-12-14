import Foundation
import PhasmaCore

/// Optional expression metadata that cannot be derived from the base host contract.
public protocol ExpressionHostMetadata: ExpressionHost {
    /// Composition background colour. Nil means the host cannot supply it.
    func expressionBackground(in compositionID: UUID) -> RGBAColor?
    /// Time display settings for a composition, or nil to use zero-based, non-drop timecode.
    func expressionTimeDisplay(in compositionID: UUID) -> ExpressionTimeDisplay?
    /// Project bits per colour channel, or nil to use the expression default of 32.
    var expressionColorDepth: Int? { get }
    /// A display name and one-based sibling index for this group or property.
    func expressionPropertyMetadata(in layer: ExpressionLayer, steps: [String]) -> ExpressionPropertyMetadata?
    /// The active camera at this composition time, or nil when no camera layer is active.
    func expressionActiveCamera(in compositionID: UUID, at time: Double) -> ExpressionLayer?
    /// Source bounds with the optional extents of shape and paragraph text layers.
    func expressionSourceRect(of layer: ExpressionLayer, at time: Double, includeExtents: Bool) throws -> Rect
    /// World-space mapping for 3D layers. Nil falls back to the base layer-to-composition transform.
    func expressionLayerToWorld(_ layer: ExpressionLayer, at time: Double) throws -> Matrix4?
}

public extension ExpressionHostMetadata {
    func expressionActiveCamera(in compositionID: UUID, at time: Double) -> ExpressionLayer? { nil }
    func expressionSourceRect(of layer: ExpressionLayer, at time: Double, includeExtents: Bool) throws -> Rect {
        try sourceRect(of: layer, at: time)
    }
    func expressionBackground(in compositionID: UUID) -> RGBAColor? { nil }
    func expressionTimeDisplay(in compositionID: UUID) -> ExpressionTimeDisplay? { nil }
    var expressionColorDepth: Int? { nil }
    func expressionPropertyMetadata(in layer: ExpressionLayer, steps: [String]) -> ExpressionPropertyMetadata? { nil }
    func expressionLayerToWorld(_ layer: ExpressionLayer, at time: Double) throws -> Matrix4? { nil }
}

/// Composition time display settings as used by AE's time conversion methods.
public struct ExpressionTimeDisplay: Sendable {
    public var startTime: Double
    public var dropFrame: Bool
    public var displaysFrames: Bool
    /// Exact tick-based display rate when the composition supplies one.
    public var frameRate: FrameRate?

    public init(startTime: Double = 0, dropFrame: Bool = false, displaysFrames: Bool = false) {
        self.startTime = startTime
        self.dropFrame = dropFrame
        self.displaysFrames = displaysFrames
    }
}

/// The name and index shown in a property's group.
public struct ExpressionPropertyMetadata: Sendable {
    public var name: String
    public var index: Int

    public init(name: String, index: Int) {
        self.name = name
        self.index = index
    }
}
