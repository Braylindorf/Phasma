// OWNER: lead (contract). The frame plan is the contract between PhasmaEval (which builds it from the
// document) and PhasmaRender (which draws it). Neither module imports the other.
import Foundation

/// Why a frame is being made. Decides how exact the picture must be and what may be skipped.
public enum RenderIntent: String, Sendable, Hashable {
    /// The person is dragging or scrubbing: a draft now beats the exact picture late. Motion blur is
    /// off, sources may be nearby frames, and the engine asks again with `.preview` when things settle.
    case interactive
    /// The exact picture at the preview's resolution: paused frames, playback, the RAM preview.
    case preview
    /// The exact picture for delivery. Guide layers are left out.
    case final
}

/// What frame to plan.
public struct RenderRequest: Hashable, Sendable {
    /// Composition time. Usually a frame boundary.
    public var time: MediaTime
    /// Rendered pixels per composition pixel: 1 (full), 0.5 (half), 0.25 (quarter).
    public var scale: Double
    public var intent: RenderIntent
    /// False leaves motion blur out whatever the switches say.
    public var allowsMotionBlur: Bool
    /// The part of the composition wanted, in composition pixels. Nil = all of it.
    public var region: Rect?
    /// Realtime playback's cap on motion-blur samples per frame. Nil (the default) = the exact
    /// picture: the composition's own shutter schedule, every sample. With a cap, the planner uses
    /// only as many evenly spaced samples as the motion in this frame needs (about one per two
    /// rendered pixels of travel, at least two while anything moves, one when nothing does), never
    /// more than the cap: a picture for playing in real time, not for keeping. It is part of the
    /// request and so of the plan's key: a capped frame is never taken for an exact one, and is
    /// never stored as one in the RAM preview.
    public var shutterSampleLimit: Int?

    public init(time: MediaTime, scale: Double = 1, intent: RenderIntent = .preview, allowsMotionBlur: Bool = true, region: Rect? = nil,
                shutterSampleLimit: Int? = nil) {
        self.time = time
        self.scale = scale
        self.intent = intent
        self.allowsMotionBlur = allowsMotionBlur
        self.region = region
        self.shutterSampleLimit = shutterSampleLimit
    }
}

/// A mask at one moment, every property sampled.
public struct PlannedMask: Hashable, Sendable {
    /// In layer pixels.
    public var path: BezierPath
    public var mode: MaskMode
    public var isInverted: Bool
    /// Pixels, horizontal and vertical.
    public var feather: Vec2
    /// 0…1.
    public var opacity: Double
    /// Pixels.
    public var expansion: Double

    public init(path: BezierPath, mode: MaskMode = .add, isInverted: Bool = false, feather: Vec2 = .zero, opacity: Double = 1, expansion: Double = 0) {
        self.path = path
        self.mode = mode
        self.isInverted = isInverted
        self.feather = feather
        self.opacity = opacity
        self.expansion = expansion
    }
}

/// An effect at one moment, every parameter sampled.
public struct PlannedEffect: Hashable, Sendable {
    public var instanceID: UUID
    public var typeID: String
    /// By `PropertySpec.id`, in the model's units (pixels are layer pixels at scale 1).
    public var params: [String: PropertyValue]
    /// Layer inputs: for each `.layer` parameter that names a layer, the index of that layer in the
    /// plan's `layers` (its isolated picture is the input). Round 1 renderers may ignore these.
    public var layerInputs: [String: Int]

    public init(instanceID: UUID, typeID: String, params: [String: PropertyValue], layerInputs: [String: Int] = [:]) {
        self.instanceID = instanceID
        self.typeID = typeID
        self.params = params
        self.layerInputs = layerInputs
    }
}

/// What a layer's own picture is, before masks and effects.
public enum PlannedContent: Sendable {
    /// No picture (a null, a camera, a sound-only layer).
    case none
    /// A decoded frame of a file, shown at `size` layer pixels.
    case media(MediaFrameRequest, size: PixelSize)
    /// Two neighbouring frames of one file mixed (frame blending): `first × (1 − weight) + second ×
    /// weight`, with `weight` in 0…1 the second frame's share. The renderer converts both frames to
    /// the layer's blend domain, mixes premultiplied values, and then applies the layer's masks and
    /// effects once to the result. The evaluator computes the pair and the weight from the layer's
    /// source time **at the plan's own time** before snapping to a frame (after conforming, stretch
    /// and time remap), so every shutter sample of a blurred layer carries the same pair and weight.
    /// It emits plain `.media` instead when the weight is 0, the two requests are equal, or the
    /// layer's switch is off; the last frame of the file blends with itself (no wrap) unless the
    /// footage loops, when the last frame of one pass blends into the first of the next.
    case mediaBlend(first: MediaFrameRequest, second: MediaFrameRequest, weight: Double, size: PixelSize)
    case solid(RGBAColor, size: PixelSize)
    /// A shape or text layer's draw list.
    case vector(VectorContent)
    /// Another composition's frame, drawn first (isolated, cropped to its own size) and then treated
    /// as this layer's picture. Its plan carries the mapped time and the same shutter schedule.
    indirect case composition(FramePlan)

    /// The content's size in layer pixels (its picture occupies 0 ..< size).
    public var size: PixelSize? {
        switch self {
        case .none, .vector: nil
        case .media(_, let size), .solid(_, let size), .mediaBlend(_, _, _, let size): size
        case .composition(let plan): plan.size
        }
    }
}

/// One layer at one shutter sample: everything sampled, nothing left to look up.
public struct LayerSample: Sendable {
    /// False when the layer has nothing to show: it is out of range at the frame's time, or its
    /// source is missing. It contributes nothing (and as a matte it reads as zero coverage). In and
    /// out points are whole frames: a layer in range at the frame's time is in range at every
    /// shutter time of that frame.
    public var isActive: Bool
    public var content: PlannedContent
    /// Where the content has pixels, in layer space: `0 ..< size` for media, solids and nested
    /// compositions; the draw list's bounds for vectors. Effects may draw outside it.
    public var bounds: Rect
    /// In the order they combine. Empty = the whole picture shows.
    public var masks: [PlannedMask]
    /// Enabled effects only, in the order they apply.
    public var effects: [PlannedEffect]
    /// Layer pixels → composition pixels, the whole parent chain multiplied in.
    public var transform: Matrix4
    /// The layer's anchor point in its own pixels. `transform × anchor` is where a 3D layer's depth
    /// is measured when a group of 3D layers is sorted (After Effects sorts by the anchor, not by
    /// the picture's corner). Unused for 2D layers.
    public var anchor: Vec3
    /// 0…1.
    public var opacity: Double
    /// The layer's own clock at this sample (for time-varying effects such as noise).
    public var layerTime: MediaTime
    /// Fingerprints the layer's picture **before placement**: content, masks and effects (and
    /// `layerTime` only when an effect depends on it). Equal keys = identical pixels at a given
    /// raster scale, so a layer that only moves or fades keeps its key.
    public var contentKey: ContentKey
    /// `contentKey` plus the transform and opacity: the layer's isolated picture in composition space.
    public var placedKey: ContentKey

    public init(isActive: Bool = true, content: PlannedContent, bounds: Rect, masks: [PlannedMask] = [], effects: [PlannedEffect] = [],
                transform: Matrix4 = .identity, anchor: Vec3 = .zero, opacity: Double = 1, layerTime: MediaTime = .zero,
                contentKey: ContentKey = .empty, placedKey: ContentKey = .empty) {
        self.isActive = isActive
        self.content = content
        self.bounds = bounds
        self.masks = masks
        self.effects = effects
        self.transform = transform
        self.anchor = anchor
        self.opacity = opacity
        self.layerTime = layerTime
        self.contentKey = contentKey
        self.placedKey = placedKey
    }
}

/// A track matte in the plan.
public struct PlannedMatte: Hashable, Sendable {
    /// The index of the provider in the plan's `layers` (it may be above or below the consumer, and
    /// it may not draw in the stack itself).
    public var providerIndex: Int
    public var channel: MatteChannel
    public var isInverted: Bool

    public init(providerIndex: Int, channel: MatteChannel = .alpha, isInverted: Bool = false) {
        self.providerIndex = providerIndex
        self.channel = channel
        self.isInverted = isInverted
    }
}

/// One layer of a frame plan.
public struct PlannedLayer: Sendable {
    public var layerID: UUID
    public var name: String
    /// False for a layer that is in the plan only because something reads it (a matte provider whose
    /// own eye is off, an effect's layer input): it is rendered in isolation but not blended into the frame.
    public var drawsInStack: Bool
    /// True = the layer's effects filter the composite beneath it; its own picture's alpha (after
    /// masks, transform, opacity and matte) is where the filtered result replaces the original.
    public var isAdjustment: Bool
    public var blendMode: BlendMode
    public var preservesTransparency: Bool
    public var is3D: Bool
    public var matte: PlannedMatte?
    /// Either one sample (the layer is drawn once, at the frame's time), or exactly one per entry of
    /// `FramePlan.shutter`, in the same order (the layer is motion-blurred: its samples are averaged).
    public var samples: [LayerSample]

    public init(layerID: UUID, name: String = "", drawsInStack: Bool = true, isAdjustment: Bool = false, blendMode: BlendMode = .normal,
                preservesTransparency: Bool = false, is3D: Bool = false, matte: PlannedMatte? = nil, samples: [LayerSample]) {
        self.layerID = layerID
        self.name = name
        self.drawsInStack = drawsInStack
        self.isAdjustment = isAdjustment
        self.blendMode = blendMode
        self.preservesTransparency = preservesTransparency
        self.is3D = is3D
        self.matte = matte
        self.samples = samples
    }

    public var isMotionBlurred: Bool { samples.count > 1 }
    /// The sample at the frame's own time (the only one, or the middle of the shutter).
    public var centerSample: LayerSample { samples[samples.count / 2] }
}

/// The view 3D layers are seen through: the composition's active camera, or the default camera when
/// it has 3D layers and no camera layer (which shows the z = 0 plane exactly as 2D layers lie).
public struct PlannedCamera: Hashable, Sendable {
    /// World space → the frame. Applied to a world point `(x, y, z, 1)`; after dividing by `w`, x and
    /// y are composition pixels and z is depth for sorting (larger = further from the camera). Points
    /// with `w ≤ 0` are behind the camera: clip them at a near plane.
    public var viewProjection: Matrix4
    /// The camera's position in world space (for sorting layers by distance and for later lighting).
    public var position: Vec3

    public init(viewProjection: Matrix4, position: Vec3) {
        self.viewProjection = viewProjection
        self.position = position
    }
}

/// Something the planner wants people to know about a frame (shown in the status bar, and listed
/// before a render starts).
public struct PlanDiagnostic: Hashable, Sendable {
    public enum Kind: String, Sendable {
        case missingMedia, unknownEffect, missingFont, expressionError, unsupported, cycle
    }

    public var kind: Kind
    public var layerID: UUID?
    /// One plain sentence.
    public var message: String

    public init(_ kind: Kind, layerID: UUID? = nil, _ message: String) {
        self.kind = kind
        self.layerID = layerID
        self.message = message
    }
}

/// Everything needed to draw one frame of a composition: a fully sampled description with no
/// reference back to the document. PhasmaEval builds one per frame; PhasmaRender draws it.
///
/// **Order of operations for a layer** (After Effects' own): source → masks → effects → transform and
/// opacity → track matte → blend into the frame with its blend mode. The picture after "transform and
/// opacity" (and after the layer's own matte) is the layer's *isolated picture*: what a track matte
/// or a layer input reads.
///
/// **Blending.** Layers are folded bottom to top over a transparent frame, on premultiplied values
/// in the plan's `blendDomain`. Normal: `C = Cs + (1 − As)·Cb`. A separable blend function B:
/// `C = (1 − As)·Cb + (1 − Ab)·Cs + As·Ab·B(cb, cs)` on unpremultiplied colours, `A = As + Ab − As·Ab`.
/// The composition's background colour is not part of the frame: the viewer and opaque exports put
/// it underneath afterwards.
///
/// **Motion blur.** `shutter` lists the sub-frame times to sample (one entry, the frame's time, when
/// nothing blurs). A blurred layer has one sample per entry; the renderer averages them with equal
/// weights. The shutter samples motion — transforms, opacity, masks, shapes, text, effect values —
/// not the layer's range or its source's clock: a blurred footage or nested-composition layer
/// shows the frame of the plan's own time in every sample. Where blurred layers interact — one overlaps another blurred layer, is another's matte,
/// or sits beneath a blurred adjustment layer or a non-normal blend — the interacting layers are
/// composited together at each shutter time and the results averaged, so the picture equals
/// sampling the whole stack at every shutter time and averaging the frames. A blurred layer that
/// interacts with nothing blurred may be averaged alone and blended once (the same result, cheaper).
public struct FramePlan: Sendable {
    public var compositionID: UUID
    public var request: RenderRequest
    /// The composition's size in composition pixels (the output is this times `request.scale`).
    public var size: PixelSize
    public var frameRate: FrameRate
    public var blendDomain: BlendDomain
    /// The viewer's backdrop and the fill for opaque exports. Not drawn into the frame.
    public var backgroundColor: RGBAColor
    /// Bottom first: each layer draws over the ones before it.
    public var layers: [PlannedLayer]
    /// How 3D layers (`PlannedLayer.is3D`) are projected. A 3D layer's sample `transform` carries its
    /// own pixels into **world space**; the renderer draws it through `camera.viewProjection ×
    /// transform`, perspective-correct. Consecutive 3D layers in the stack form a group drawn far to
    /// near by the depth of their anchor (stack order breaks ties); a 2D layer between them separates
    /// groups. 2D layers ignore the camera: their `transform` goes straight to composition pixels.
    /// Nil when the plan has no 3D layers.
    public var camera: PlannedCamera?
    /// The camera at each shutter time, one per entry of `shutter` in the same order, when the view
    /// changes while the shutter is open (a camera move, a zoom, a cut between cameras). A
    /// motion-blurred 3D layer's sample *i* is drawn through `cameraSamples[i]`; a layer with a single
    /// sample is drawn through `camera`. Nil = `camera` at every shutter time. (As in After Effects,
    /// a camera move blurs only the 3D layers whose motion blur switch is on.)
    public var cameraSamples: [PlannedCamera]?
    /// Composition times of the shutter samples, ascending. Never empty.
    public var shutter: [MediaTime]
    /// Fingerprints the whole frame: every contributor's placed key in order, mattes, blend modes,
    /// the size, scale, intent-dependent choices and blend domain. Equal keys = identical frames.
    public var key: ContentKey
    public var diagnostics: [PlanDiagnostic]

    public init(compositionID: UUID, request: RenderRequest, size: PixelSize, frameRate: FrameRate = .fps30,
                blendDomain: BlendDomain = .display, backgroundColor: RGBAColor = .black, layers: [PlannedLayer] = [],
                shutter: [MediaTime]? = nil, key: ContentKey = .empty, diagnostics: [PlanDiagnostic] = []) {
        self.compositionID = compositionID
        self.request = request
        self.size = size
        self.frameRate = frameRate
        self.blendDomain = blendDomain
        self.backgroundColor = backgroundColor
        self.layers = layers
        self.shutter = shutter ?? [request.time]
        self.key = key
        self.diagnostics = diagnostics
    }

    public var time: MediaTime { request.time }

    /// The camera a layer's sample is drawn through: `cameraSamples[shutterIndex]` for a layer with
    /// one sample per shutter time (its middle sample when `shutterIndex` is nil), else `camera`.
    public func camera(for layer: PlannedLayer, shutterIndex: Int?) -> PlannedCamera? {
        guard layer.samples.count > 1, let cameraSamples else { return camera }
        let index = shutterIndex ?? layer.samples.count / 2
        return cameraSamples.indices.contains(index) ? cameraSamples[index] : camera
    }

    /// The size of the frame the renderer produces: the composition's size times the request's
    /// scale, rounded to even numbers.
    public var outputSize: PixelSize { request.scale == 1 ? size : size.scaled(by: request.scale) }

    /// Every decoded frame this plan needs, including those inside nested compositions.
    public var mediaRequests: Set<MediaFrameRequest> {
        var result = Set<MediaFrameRequest>()
        collect(into: &result)
        return result
    }

    private func collect(into result: inout Set<MediaFrameRequest>) {
        for layer in layers {
            for sample in layer.samples where sample.isActive {
                switch sample.content {
                case .media(let request, _): result.insert(request)
                case .mediaBlend(let first, let second, _, _):
                    result.insert(first)
                    result.insert(second)
                case .composition(let plan): plan.collect(into: &result)
                case .none, .solid, .vector: break
                }
            }
        }
    }
}
