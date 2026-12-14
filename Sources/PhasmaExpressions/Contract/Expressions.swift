// OWNER: lead (contract). The public signatures and their documented meaning are fixed.
// ExpressionProgram is implemented in Interpreter/ExpressionProgram.swift.
//
// Phasma's expressions are After Effects' expressions: a JavaScript-syntax language (expressions,
// let/var/const, if/else, loops, functions, arrays, Math) with After Effects' names (`time`, `value`,
// `wiggle`, `loopOut`, `linear`, `ease`, `thisComp.layer("…")`, `effect("…")("…")`, `transform.position`,
// `valueAtTime`, …), run by our own interpreter — no JavaScript engine. Deterministic (seeded noise, no
// clock, no I/O), with one budget of steps shared by an evaluation and everything it calls.
import Foundation
import PhasmaCore

/// Why an expression couldn't be compiled or run. Shown beside the property; the property then
/// shows its keyframed value.
public struct ExpressionError: Error, Hashable, Sendable, CustomStringConvertible {
    /// One plain sentence.
    public var message: String
    /// One-based line and column in the source, when known.
    public var line: Int?
    public var column: Int?

    public init(_ message: String, line: Int? = nil, column: Int? = nil) {
        self.message = message
        self.line = line
        self.column = column
    }

    public var description: String { line.map { "Line \($0): \(message)" } ?? message }
}

/// A layer as an expression sees it.
public struct ExpressionLayer: Hashable, Sendable {
    public var compositionID: UUID
    public var layerID: UUID
    public var name: String
    /// One-based, counting from the top of the stack, as After Effects' `index`.
    public var index: Int
    /// Seconds of composition time.
    public var inPoint: Double
    public var outPoint: Double
    public var startTime: Double
    /// The size of the layer's own picture in pixels.
    public var width: Double
    public var height: Double
    public var hasParent: Bool

    public init(compositionID: UUID, layerID: UUID, name: String, index: Int, inPoint: Double, outPoint: Double, startTime: Double,
                width: Double, height: Double, hasParent: Bool) {
        self.compositionID = compositionID
        self.layerID = layerID
        self.name = name
        self.index = index
        self.inPoint = inPoint
        self.outPoint = outPoint
        self.startTime = startTime
        self.width = width
        self.height = height
        self.hasParent = hasParent
    }
}

/// A composition as an expression sees it.
public struct ExpressionComposition: Hashable, Sendable {
    public var compositionID: UUID
    public var name: String
    public var width: Double
    public var height: Double
    /// Seconds.
    public var duration: Double
    public var frameDuration: Double
    public var layerCount: Int

    public init(compositionID: UUID, name: String, width: Double, height: Double, duration: Double, frameDuration: Double, layerCount: Int) {
        self.compositionID = compositionID
        self.name = name
        self.width = width
        self.height = height
        self.duration = duration
        self.frameDuration = frameDuration
        self.layerCount = layerCount
    }
}

/// A keyframe as an expression sees it (`key(n)`, `nearestKey(t)`, `numKeys`).
public struct ExpressionKey: Hashable, Sendable {
    /// One-based.
    public var index: Int
    /// Seconds of composition time.
    public var time: Double
    public var value: PropertyValue

    public init(index: Int, time: Double, value: PropertyValue) {
        self.index = index
        self.time = time
        self.value = value
    }
}

/// The document as expressions reach it. PhasmaEval implements this over one immutable project
/// snapshot; the interpreter knows nothing else about the document. Every time is in **seconds of
/// composition time** of the composition the layer belongs to.
///
/// Calls may recurse: reading a property that has its own expression evaluates that expression. The
/// host detects a property that (directly or through others) reads itself at the same time and
/// throws; the interpreter passes the error through.
public protocol ExpressionHost {
    /// The composition with this id, or (name given) the composition of that name anywhere in the project.
    func composition(_ id: UUID) -> ExpressionComposition?
    func composition(named name: String) -> ExpressionComposition?

    /// A layer by its one-based index from the top, or by name (the topmost layer of that name).
    func layer(in compositionID: UUID, index: Int) -> ExpressionLayer?
    func layer(in compositionID: UUID, named name: String) -> ExpressionLayer?
    func parent(of layer: ExpressionLayer) -> ExpressionLayer?

    /// Finds a property by the names an expression uses, starting at the layer: each step is a group
    /// or property name as shown in the outline ("Transform", "Position", "Effects", "Glow", "Radius",
    /// "Masks", "Mask 1", "Mask Path", "Contents", "Rectangle 1", "Fill 1", "Color", "Text", "Source Text")
    /// or its stable id ("transform", "position", …), compared without regard to case or spaces.
    /// An integer step is a one-based index into the group (`effect(1)`, `mask(2)`).
    func property(of layer: ExpressionLayer, steps: [String]) -> PropertyAddress?

    /// The property's value at `time`. `preExpression` true = its keyframed value only (what `value`
    /// is inside the property's own expression); false = with its expression applied.
    func value(of address: PropertyAddress, at time: Double, preExpression: Bool) throws -> PropertyValue?

    /// The property's rate of change at `time`, per second, one number per dimension.
    func velocity(of address: PropertyAddress, at time: Double) throws -> [Double]

    /// The property's keyframes in time order (empty when it isn't animated).
    func keys(of address: PropertyAddress) -> [ExpressionKey]

    /// The matrix from the layer's pixel space to its composition's pixel space at `time`.
    func layerToComposition(_ layer: ExpressionLayer, at time: Double) throws -> Matrix4

    /// The rectangle of the layer's content in its own pixel space at `time` (`sourceRectAtTime`).
    func sourceRect(of layer: ExpressionLayer, at time: Double) throws -> Rect

    /// Layer and composition markers nearest to / listed for expressions (`marker.key(n)`, `marker.nearestKey(t)`).
    func markers(of layer: ExpressionLayer?, in compositionID: UUID) -> [ExpressionKey]
}

/// Where and when one evaluation happens.
public struct ExpressionContext: Sendable {
    /// The property the expression is on (`thisProperty`, `thisLayer`, `thisComp`).
    public var address: PropertyAddress
    /// Seconds of composition time (`time`).
    public var time: Double
    /// The property's keyframed value at `time` (`value`).
    public var value: PropertyValue
    /// The most interpreter steps this evaluation — and everything it calls through the host — may
    /// take before it is stopped with an error.
    public var stepBudget: Int

    public init(address: PropertyAddress, time: Double, value: PropertyValue, stepBudget: Int = 200_000) {
        self.address = address
        self.time = time
        self.value = value
        self.stepBudget = stepBudget
    }
}
