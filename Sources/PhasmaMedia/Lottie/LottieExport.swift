import Foundation
import ImageIO
import PhasmaCore
import UniformTypeIdentifiers

final class LottieWriter {
    private let project: Project
    private let rate: FrameRate
    private var warnings = LottieWarnings()
    private var assets: [LottieObject] = []
    private var knownAssets = Set<UUID>()
    private var fontNames = Set<String>()

    init(project: Project, rate: FrameRate) {
        self.project = project
        self.rate = rate
    }

    func write(_ composition: Composition, to url: URL) throws -> [String] {
        if project.validate().contains(where: { $0.severity == .error }) {
            throw PhasmaError("The project has invalid values and could not be exported to Lottie.")
        }
        var document = encode(composition)
        guard !document.objects("layers").isEmpty || !composition.markers.isEmpty || composition.layers.isEmpty else {
            throw PhasmaError("The composition has no layers that Lottie can export.")
        }
        document["v"] = "5.12.2"
        document["fr"] = rate.fps
        document["assets"] = assets
        if !fontNames.isEmpty { document["fonts"] = ["list": fontNames.sorted().map(LottieFonts.record)] }
        do {
            let data = try JSONSerialization.data(withJSONObject: document, options: [.sortedKeys, .withoutEscapingSlashes])
            try data.write(to: url, options: .atomic)
        } catch {
            throw PhasmaError("The Lottie JSON could not be written.")
        }
        return warnings.messages
    }

    private func encode(_ composition: Composition) -> LottieObject {
        let clock = LottieClock(rate: rate)
        if composition.frameRate != rate { warn(composition.name, "This precomposition was exported at the main animation's frame rate.") }
        if composition.blendDomain != .display { warn(composition.name, "The linear-light blend setting was left out.") }
        if composition.workArea.start != .zero || composition.workArea.duration != composition.duration {
            warn(composition.name, "The custom work area was left out.")
        }
        if composition.motionBlurEnabled && composition.layers.contains(where: { $0.switches.hasMotionBlur }) {
            warn(composition.name, "Motion blur was left out.")
        }
        if !composition.guides.isEmpty { warn(composition.name, "The composition guides were left out.") }
        let solo = composition.layers.contains(where: { $0.switches.isSolo })
        let candidates = composition.layers.enumerated().compactMap { index, layer -> (Layer, LottieObject)? in
            guard let encoded = encode(layer, index: index + 1, solo: solo) else { return nil }
            return (layer, encoded)
        }
        let indices = Dictionary(uniqueKeysWithValues: candidates.compactMap { layer, object in
            object.integer("ind").map { (layer.id, $0) }
        })
        let matteIDs = Set(candidates.compactMap { $0.0.matte?.layerID })
        var nextIndex = composition.layers.count + 1
        var matteCopies: [UUID: Int] = [:]
        for (layer, object) in candidates where matteIDs.contains(layer.id) && !object.flag("hd") {
            matteCopies[layer.id] = nextIndex
            nextIndex += 1
            warn(layer.name, "The visible matte was also exported as a separate track matte layer.")
        }
        var records: [LottieObject] = []
        for (layer, var object) in candidates {
            if let parent = layer.parentID {
                if let index = indices[parent] { object["parent"] = index }
                else { warn(layer.name, "Its parent could not be exported.") }
            }
            if let matte = layer.matte {
                if let index = matteCopies[matte.layerID] ?? indices[matte.layerID] {
                    object["tt"] = (matte.channel == .alpha ? 1 : 3) + (matte.isInverted ? 1 : 0)
                    object["tp"] = index
                } else { warn(layer.name, "Its track matte could not be exported.") }
            }
            let isMatte = matteIDs.contains(layer.id)
            if let copyIndex = matteCopies[layer.id] {
                var copy = object
                copy["ind"] = copyIndex
                copy["nm"] = layer.name + " Matte"
                copy["td"] = 1
                copy.removeValue(forKey: "hd")
                records.append(copy)
            }
            if isMatte && matteCopies[layer.id] == nil {
                object["td"] = 1
                object.removeValue(forKey: "hd")
            }
            records.append(object)
        }
        var object: LottieObject = ["nm": composition.name, "w": composition.size.width, "h": composition.size.height,
                      "ip": 0, "op": clock.frame(composition.duration), "ddd": composition.layers.contains(where: { $0.switches.is3D }) ? 1 : 0,
                      "layers": records]
        if !composition.markers.isEmpty { object["markers"] = markers(composition.markers, clock: clock) }
        return object
    }

    private func encode(_ layer: Layer, index: Int, solo: Bool) -> LottieObject? {
        let notify: LottieWarning = { self.warn(layer.name, $0) }
        if layer.switches.isGuide { notify("The guide layer was left out."); return nil }
        if layer.switches.isAdjustment { notify("The adjustment layer was left out."); return nil }
        let clock = LottieClock(rate: rate)
        let properties = LottiePropertyWriter(clock: LottieClock(rate: rate, origin: clock.frame(layer.startTime)), warn: notify)
        var object: LottieObject = [
            "ind": index, "nm": layer.name, "ip": clock.frame(layer.inPoint), "op": clock.frame(layer.outPoint),
            "st": clock.frame(layer.startTime), "sr": layer.stretch / 100, "ao": 0,
            "ddd": layer.switches.is3D ? 1 : 0, "hd": !layer.switches.isVisible || (solo && !layer.switches.isSolo)
        ]
        switch layer.source {
        case .null: object["ty"] = 3
        case .shape(let data):
            object["ty"] = 4
            object["shapes"] = properties.shapes(data.contents)
        case .solid(let solid):
            if solid.color.alpha != 1 || [solid.color.red, solid.color.green, solid.color.blue].contains(where: { !(0...1).contains($0) }) {
                notify("The solid color was exported as opaque 8-bit RGB.")
            }
            object["ty"] = 1
            object["sw"] = solid.size.width
            object["sh"] = solid.size.height
            object["sc"] = Self.hex(solid.color)
        case .text(let data):
            object["ty"] = 5
            object["t"] = properties.text(data, fontNames: &fontNames)
        case .precomp(let id):
            guard let nested = project.composition(id) else { notify("The missing precomposition was left out."); return nil }
            if knownAssets.insert(id).inserted {
                var asset = encode(nested)
                asset["id"] = id.uuidString
                assets.append(asset)
            }
            object["ty"] = 0
            object["refId"] = id.uuidString
            object["w"] = nested.size.width
            object["h"] = nested.size.height
        case .footage(let id):
            guard let asset = project.asset(id), asset.kind == .image else {
                notify("Movie, audio, or missing footage was left out."); return nil
            }
            guard image(asset, warn: notify) else { notify("The image file could not be embedded."); return nil }
            object["ty"] = 2
            object["refId"] = id.uuidString
        case .camera:
            notify("The camera layer was left out."); return nil
        }
        let transform = layer.transform
        var ks: LottieObject = [
            "a": properties.write(transform.anchorPoint), "p": properties.layerPosition(transform, is3D: layer.switches.is3D),
            "s": properties.write(transform.scale), "o": properties.write(transform.opacity)
        ]
        if layer.switches.is3D {
            ks["rz"] = properties.write(transform.rotation)
            ks["rx"] = properties.write(transform.xRotation)
            ks["ry"] = properties.write(transform.yRotation)
            ks["or"] = properties.write(transform.orientation)
        } else { ks["r"] = properties.write(transform.rotation) }
        object["ks"] = ks
        if layer.switches.collapsesTransformations { object["ct"] = 1 }
        if layer.switches.preservesTransparency { notify("Preserve Underlying Transparency was left out.") }
        if let blend = lottieBlendModes.firstIndex(of: layer.blendMode) { object["bm"] = blend }
        else { notify("An unsupported blend mode was replaced with Normal.") }
        if layer.isTimeRemapEnabled { object["tm"] = properties.write(layer.timeRemap) }
        if !layer.masks.isEmpty {
            object["hasMask"] = true
            object["masksProperties"] = properties.masks(layer.masks)
        }
        if layer.switches.effectsEnabled, !layer.effects.isEmpty {
            let encoded = properties.effects(layer.effects, layerName: layer.name, emitDirectWarning: { self.warnings.append($0) })
            if !encoded.isEmpty { object["ef"] = encoded }
        }
        if !layer.markers.isEmpty { object["markers"] = markers(layer.markers, clock: properties.clock) }
        return object
    }

    private func image(_ asset: MediaAsset, warn: LottieWarning) -> Bool {
        if knownAssets.contains(asset.id) { return true }
        let scope = FileScope(asset)
        defer { withExtendedLifetime(scope) {} }
        guard let size = asset.info.video?.displaySize,
              let input = try? Data(contentsOf: scope.url, options: .mappedIfSafe),
              input.count <= LottieFile.maximumImageSize,
              let source = CGImageSourceCreateWithData(input as CFData, nil),
              let identifier = CGImageSourceGetType(source) as String? else { return false }
        let data: Data
        let format: LottieImageFormat
        if let original = LottieImageFormat(identifier), original == .png || original == .jpeg {
            data = input
            format = original
        } else {
            let buffer = NSMutableData()
            guard let destination = CGImageDestinationCreateWithData(buffer, UTType.png.identifier as CFString, 1, nil) else {
                return false
            }
            CGImageDestinationAddImageFromSource(destination, source, 0, nil)
            guard CGImageDestinationFinalize(destination), buffer.length <= LottieFile.maximumImageSize else { return false }
            data = buffer as Data
            format = .png
            warn("The image was converted to PNG for export.")
        }
        assets.append(["id": asset.id.uuidString, "nm": asset.name, "w": size.width, "h": size.height,
                       "u": "", "e": 1, "p": "data:\(format.mime);base64,\(data.base64EncodedString())"])
        knownAssets.insert(asset.id)
        return true
    }

    private func markers(_ markers: [Marker], clock: LottieClock) -> [LottieObject] {
        let durationClock = LottieClock(rate: rate)
        return markers.map { ["tm": clock.frame($0.time), "dr": durationClock.frame($0.duration), "cm": $0.comment] }
    }

    private func warn(_ name: String, _ message: String) { warnings.append("“\(name)” — \(message)") }

    private static func hex(_ color: RGBAColor) -> String {
        func channel(_ value: Double) -> Int { Int((min(1, max(0, value)) * 255).rounded()) }
        return String(format: "#%02X%02X%02X", channel(color.red), channel(color.green), channel(color.blue))
    }
}

extension LottiePropertyWriter {
    func masks(_ masks: [Mask]) -> [LottieObject] {
        masks.map { mask in
            let code = lottieMaskModes.first(where: { $0.value == mask.mode })?.key ?? "n"
            var object: LottieObject = [
                "nm": mask.name, "mode": code, "inv": mask.isInverted,
                "pt": write(mask.path), "o": write(mask.opacity), "x": write(mask.expansion)
            ]
            if mask.feather.base.vec2 != .zero || mask.feather.isAnimated || mask.feather.expression != nil {
                object["f"] = write(mask.feather)
            }
            return object
        }
    }
}
