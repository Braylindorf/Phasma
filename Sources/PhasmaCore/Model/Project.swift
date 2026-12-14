// OWNER: lead (contract)
import Foundation

/// A folder in the project panel.
public struct ProjectFolder: Identifiable, Hashable, Codable, Sendable {
    public var id: UUID
    public var name: String
    public var parentID: UUID?

    public init(id: UUID = UUID(), name: String, parentID: UUID? = nil) {
        self.id = id
        self.name = name
        self.parentID = parentID
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(id: try c.value(.id, or: UUID()), name: try c.value(.name, or: ""),
                  parentID: try c.decodeIfPresent(UUID.self, forKey: .parentID))
    }
}

/// Which values layers are blended in.
public enum BlendDomain: String, Codable, Sendable, CaseIterable {
    /// Display-referred: Rec. 709 primaries with the BT.709 transfer curve applied (gamma-encoded
    /// values), as After Effects, Photoshop and Lottie blend by default. 50% white over black reads 0.5.
    case display
    /// Linear light: the same primaries, values proportional to light ("blend colours using 1.0
    /// gamma"). Stored from day one; rendered from Round 2. A renderer that can't draw a stored domain
    /// reports it rather than drawing it wrongly.
    case linear
}

/// How a composition's motion blur is sampled. For a frame of duration `T` at composition time `t`,
/// sample `i` of `N` is taken at `t + T × (phase + angle × (i + 0.5) / N) / 360`.
public struct MotionBlurSettings: Hashable, Codable, Sendable {
    /// Degrees the shutter is open: 180 = half the frame's duration.
    public var shutterAngle: Double
    /// Degrees from the frame's time to the shutter's opening: −90 centres a 180° shutter on the frame.
    public var shutterPhase: Double
    /// The most sub-frame samples a moving layer gets at full quality. The renderer uses fewer for
    /// layers that barely move and for draft previews.
    public var samplesPerFrame: Int

    public init(shutterAngle: Double = 180, shutterPhase: Double = -90, samplesPerFrame: Int = 16) {
        self.shutterAngle = shutterAngle
        self.shutterPhase = shutterPhase
        self.samplesPerFrame = samplesPerFrame
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(shutterAngle: try c.value(.shutterAngle, or: 180), shutterPhase: try c.value(.shutterPhase, or: -90),
                  samplesPerFrame: try c.value(.samplesPerFrame, or: 16))
    }
}

/// A guide line in a composition's viewer. Guides are saved with the composition and never render.
public struct CompositionGuide: Hashable, Codable, Sendable, Identifiable {
    public enum Orientation: String, Codable, Sendable { case horizontal, vertical }

    public var id: UUID
    public var orientation: Orientation
    /// Composition pixels: y for a horizontal guide, x for a vertical one.
    public var position: Double

    public init(id: UUID = UUID(), orientation: Orientation, position: Double) {
        self.id = id
        self.orientation = orientation
        self.position = position
    }
}

/// A composition: a frame size, a frame rate, a length, and a stack of layers.
public struct Composition: Identifiable, Hashable, Codable, Sendable {
    public var id: UUID
    public var name: String
    /// Square pixels.
    public var size: PixelSize
    public var frameRate: FrameRate
    /// A whole number of frames.
    public var duration: MediaTime
    /// Shown behind the layers in the viewer and filled into opaque exports. The composition's own
    /// picture is transparent where no layer covers it: nested and alpha exports see no background.
    public var backgroundColor: RGBAColor
    /// The part previewed and rendered by default. Frame-aligned, inside 0 ..< duration.
    public var workArea: TimeRange
    /// The top layer first: index 0 is the front of the picture and the first row of the timeline.
    public var layers: [Layer]
    public var markers: [Marker]
    /// The composition's master motion-blur switch: off = no layer blurs.
    public var motionBlurEnabled: Bool
    public var motionBlur: MotionBlurSettings
    public var blendDomain: BlendDomain
    /// The timeline's "hide shy layers" switch.
    public var hidesShyLayers: Bool
    /// The viewer's guide lines.
    public var guides: [CompositionGuide] = []
    /// The project folder it sits in; nil = the top level.
    public var folderID: UUID?
    public var label: LabelColor

    public init(id: UUID = UUID(), name: String = "Comp 1", size: PixelSize = .hd1080, frameRate: FrameRate = .fps30,
                duration: MediaTime = MediaTime(seconds: 10), backgroundColor: RGBAColor = .black) {
        self.id = id
        self.name = name
        self.size = size
        self.frameRate = frameRate
        self.duration = duration
        self.backgroundColor = backgroundColor
        workArea = TimeRange(start: .zero, duration: duration)
        layers = []
        markers = []
        motionBlurEnabled = true
        motionBlur = MotionBlurSettings()
        blendDomain = .display
        hidesShyLayers = false
        folderID = nil
        label = .violet
    }

    public var frameCount: Int { frameRate.frameIndex(at: duration) }

    public func layer(_ id: UUID) -> Layer? { layers.first { $0.id == id } }
    public func layerIndex(_ id: UUID) -> Int? { layers.firstIndex { $0.id == id } }

    public mutating func updateLayer(_ id: UUID, _ body: (inout Layer) -> Void) {
        guard let index = layerIndex(id) else { return }
        body(&layers[index])
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(id: try c.value(.id, or: UUID()), name: try c.value(.name, or: "Comp"),
                  size: try c.value(.size, or: .hd1080), frameRate: try c.value(.frameRate, or: .fps30),
                  duration: try c.value(.duration, or: MediaTime(seconds: 10)),
                  backgroundColor: try c.value(.backgroundColor, or: .black))
        workArea = try c.value(.workArea, or: TimeRange(start: .zero, duration: duration))
        layers = try c.lenientArray(.layers)
        markers = try c.lenientArray(.markers)
        motionBlurEnabled = try c.value(.motionBlurEnabled, or: true)
        motionBlur = try c.value(.motionBlur, or: MotionBlurSettings())
        blendDomain = c.lenient(.blendDomain, or: .display)
        hidesShyLayers = try c.value(.hidesShyLayers, or: false)
        guides = c.lenient(.guides, or: [])
        folderID = try c.decodeIfPresent(UUID.self, forKey: .folderID)
        label = c.lenient(.label, or: .violet)
    }
}

/// Everything a project file holds. A value: copy it freely, snapshot it for undo.
///
/// The model is values all the way down (`Project` → `Composition` → `Layer` → properties). Never hold
/// a reference into it: hold ids and look things up. Undo is a stack of whole `Project` values, which
/// copy-on-write makes cheap.
public struct Project: Hashable, Codable, Sendable {
    public static let currentFormatVersion = 1

    public var formatVersion: Int
    public var id: UUID
    public var name: String
    public var assets: [MediaAsset]
    public var folders: [ProjectFolder]
    public var compositions: [Composition]
    /// The sample rate compositions mix sound at.
    public var audioSampleRate: Double

    public init(id: UUID = UUID(), name: String = "Untitled") {
        formatVersion = Self.currentFormatVersion
        self.id = id
        self.name = name
        assets = []
        folders = []
        compositions = []
        audioSampleRate = 48_000
    }

    public func asset(_ id: UUID) -> MediaAsset? { assets.first { $0.id == id } }
    public func composition(_ id: UUID) -> Composition? { compositions.first { $0.id == id } }

    public mutating func updateComposition(_ id: UUID, _ body: (inout Composition) -> Void) {
        guard let index = compositions.firstIndex(where: { $0.id == id }) else { return }
        body(&compositions[index])
    }

    public mutating func updateLayer(_ layerID: UUID, in compositionID: UUID, _ body: (inout Layer) -> Void) {
        updateComposition(compositionID) { $0.updateLayer(layerID, body) }
    }

    /// The pixel size of a layer's own picture: the footage's display size, the solid's size, the
    /// nested composition's size, 100 × 100 for a null. Shape and text layers have no fixed size (their
    /// space is the composition's, and their content's bounds come from PhasmaVector): they and cameras
    /// report the containing composition's size.
    public func sourceSize(of layer: Layer, in composition: Composition) -> PixelSize {
        switch layer.source {
        case .footage(let id): return asset(id)?.info.video?.displaySize ?? composition.size
        case .solid(let solid): return solid.size
        case .precomp(let id): return self.composition(id)?.size ?? composition.size
        case .null: return PixelSize(width: 100, height: 100)
        case .text, .shape, .camera: return composition.size
        }
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(id: try c.value(.id, or: UUID()), name: try c.value(.name, or: "Untitled"))
        formatVersion = try c.value(.formatVersion, or: 1)
        assets = try c.lenientArray(.assets)
        folders = try c.lenientArray(.folders)
        compositions = try c.lenientArray(.compositions)
        audioSampleRate = try c.value(.audioSampleRate, or: 48_000)
    }
}
