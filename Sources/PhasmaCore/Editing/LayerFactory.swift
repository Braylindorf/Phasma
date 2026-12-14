// OWNER: lead (contract)
import Foundation

/// Making new layers the way the Layer ▸ New menu does: centred in the composition, spanning its
/// whole length (or the footage's length), named as After Effects names them.
extension Layer {
    private static func centered(_ size: PixelSize, in composition: Composition) -> LayerTransform {
        LayerTransform(anchor: Vec2(Double(size.width) / 2, Double(size.height) / 2),
                       position: Vec2(Double(composition.size.width) / 2, Double(composition.size.height) / 2))
    }

    /// A solid the size of the composition (or `size`).
    public static func solid(name: String? = nil, color: RGBAColor, size: PixelSize? = nil, in composition: Composition) -> Layer {
        let size = size ?? composition.size
        return Layer(name: name ?? "Solid \(composition.layers.count + 1)", source: .solid(SolidSource(color: color, size: size)),
                     outPoint: composition.duration, transform: centered(size, in: composition))
    }

    /// An adjustment layer: a composition-sized solid with the adjustment switch on.
    public static func adjustment(name: String? = nil, in composition: Composition) -> Layer {
        var layer = solid(name: name ?? "Adjustment Layer \(composition.layers.count + 1)", color: .white, in: composition)
        layer.switches.isAdjustment = true
        layer.label = .lavender
        return layer
    }

    /// A null object: no picture, its anchor at the top-left of its 100 × 100 space, centred in the composition.
    public static func null(name: String? = nil, in composition: Composition) -> Layer {
        Layer(name: name ?? "Null \(composition.layers.count + 1)", source: .null, outPoint: composition.duration,
              transform: LayerTransform(position: Vec2(Double(composition.size.width) / 2, Double(composition.size.height) / 2)))
    }

    /// A point-text layer whose origin (the start of the first baseline) is at `position`, or the
    /// composition's centre.
    public static func text(_ document: TextDocument, name: String? = nil, position: Vec2? = nil, in composition: Composition) -> Layer {
        let place = position ?? Vec2(Double(composition.size.width) / 2, Double(composition.size.height) / 2)
        let title = name ?? (document.text.isEmpty ? "Text" : String(document.text.prefix(40)))
        return Layer(name: title, source: .text(TextLayerData(document)), outPoint: composition.duration,
                     transform: LayerTransform(position: place))
    }

    /// A shape layer. Its space is the composition's: a new shape layer sits with its origin at the
    /// composition's centre, so shapes drawn around (0, 0) appear in the middle.
    public static func shape(_ data: ShapeLayerData, name: String? = nil, in composition: Composition) -> Layer {
        Layer(name: name ?? "Shape Layer \(composition.layers.count + 1)", source: .shape(data), outPoint: composition.duration,
              transform: LayerTransform(position: Vec2(Double(composition.size.width) / 2, Double(composition.size.height) / 2)))
    }

    /// A two-node camera with a 50 mm-equivalent zoom, placed so layers at z = 0 fill the frame as
    /// they would without a camera.
    public static func camera(name: String? = nil, in composition: Composition) -> Layer {
        let zoom = Double(composition.size.width) * 50 / 36
        var layer = Layer(name: name ?? "Camera \(composition.layers.count + 1)", source: .camera(CameraData(zoom: zoom)),
                          outPoint: composition.duration)
        layer.switches.is3D = true
        let center = Vec3(Double(composition.size.width) / 2, Double(composition.size.height) / 2, 0)
        layer.transform.anchorPoint = .vec3(0, 0, 0, spatial: true)
        layer.transform.position = .vec3(center.x, center.y, -zoom, spatial: true)
        layer.transform.scale = .vec3(100, 100, 100)
        if case .camera(var data) = layer.source {
            data.properties["pointOfInterest"] = AnimatedProperty(.vec3(center), isSpatial: true)
            layer.source = .camera(data)
        }
        return layer
    }

    /// A layer showing `asset`, starting at `start`: as long as the footage (stills and sound-less
    /// images last to the composition's end), centred.
    public static func footage(_ asset: MediaAsset, at start: MediaTime = .zero, in composition: Composition) -> Layer {
        let size = asset.info.video?.displaySize ?? composition.size
        let length = asset.kind == .image || asset.info.duration <= .zero ? composition.duration - start : asset.info.duration
        let end = composition.frameRate.round(start + max(length, composition.frameRate.frameDuration))
        var layer = Layer(name: asset.name, source: .footage(assetID: asset.id), startTime: start, inPoint: start, outPoint: end,
                          transform: asset.hasVideo ? centered(size, in: composition) : LayerTransform())
        if !asset.hasVideo { layer.switches.isVisible = false }
        return layer
    }

    /// A layer showing another composition, centred, as long as that composition.
    public static func precomp(_ nested: Composition, at start: MediaTime = .zero, in composition: Composition) -> Layer {
        Layer(name: nested.name, source: .precomp(compositionID: nested.id), startTime: start, inPoint: start,
              outPoint: start + nested.duration, transform: centered(nested.size, in: composition))
    }
}
