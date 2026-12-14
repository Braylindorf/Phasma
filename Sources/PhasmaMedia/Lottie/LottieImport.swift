import Foundation
import PhasmaCore

// https://lottie.github.io/lottie-spec/latest/specs/layers/
final class LottieReader {
    private let file: LottieFile
    private let mediaDirectory: URL?
    private let rate: FrameRate
    private lazy var fonts = LottieFonts(file.root.object("fonts")?.objects("list") ?? [])
    private var warnings = LottieWarnings()
    private var images: [String: MediaAsset] = [:]
    private var nestedIDs: [String: UUID] = [:]
    private var nesting: [UUID: Set<UUID>] = [:]

    init(file: LottieFile, mediaDirectory: URL?) throws {
        self.file = file
        self.mediaDirectory = mediaDirectory
        guard let rate = file.root.number("fr").flatMap(lottieRate) else {
            throw PhasmaError("The Lottie animation has an invalid frame rate.")
        }
        self.rate = rate
    }

    func read() throws -> LottieImport {
        let root = file.root
        for warning in file.archiveWarnings { warnings.append(warning) }
        if !(root.objects("chars")).isEmpty { warnings.append("Embedded glyph outlines were replaced with editable text where available.") }
        if root["slots"] != nil { warnings.append("Animation slot overrides were left out.") }
        guard let size = LottieFile.size(root), let start = root.number("ip"), let end = root.number("op") else {
            throw PhasmaError("The Lottie animation has no valid composition range.")
        }
        let rootDuration = duration(from: start, to: end)
        if (end - start).rounded() != end - start {
            warnings.append("The animation duration was rounded up to a whole frame.")
        }
        var main = Composition(name: root.string("nm") ?? file.url.deletingPathExtension().lastPathComponent,
                               size: size, frameRate: rate, duration: rootDuration)

        let assets = root.objects("assets")
        let precomps = assets.filter { $0["layers"] is [Any] }
        var sizes: [String: PixelSize] = [:]
        var names: [String: String] = [:]
        let layerRecords = root.objects("layers") + precomps.flatMap { $0.objects("layers") }
        for record in layerRecords where record.integer("ty") == 0 {
            if let ref = record.string("refId") {
                if let dimensions = LottieFile.size(record) {
                    if let first = sizes[ref], first != dimensions {
                        warnings.append("The precomposition “\(ref)” is referenced with several clipping sizes and uses the first.")
                    } else { sizes[ref] = dimensions }
                }
                if names[ref] == nil { names[ref] = record.string("nm") }
            }
        }
        var imageAssets: [MediaAsset] = []
        var nested: [(Composition, LottieObject, Double)] = []
        var seen = Set<String>()
        var missingImages = Set<String>()
        for object in assets {
            guard let id = object.string("id"), !id.isEmpty else {
                warnings.append("An asset has no usable identifier.")
                continue
            }
            guard seen.insert(id).inserted else {
                warnings.append("A duplicate asset named “\(id)” was left out.")
                continue
            }
            if object["layers"] is [Any] {
                let start = object.number("ip") ?? 0
                let nestedEnd = object.number("op") ?? max(end - (root.number("ip") ?? 0),
                    object.objects("layers").compactMap { $0.number("op") }.max() ?? 0)
                let comp = Composition(name: object.string("nm") ?? names[id] ?? id,
                                       size: LottieFile.size(object) ?? sizes[id] ?? size,
                                       frameRate: rate, duration: duration(from: start, to: nestedEnd))
                nestedIDs[id] = comp.id
                nested.append((comp, object, start))
            } else if let asset = try? file.image(object, rate: rate, directory: mediaDirectory) {
                images[id] = asset
                imageAssets.append(asset)
            } else {
                missingImages.insert(id)
            }
        }

        populate(&main, from: root, origin: start)
        var compositions = [main]
        for (var comp, record, origin) in nested {
            populate(&comp, from: record, origin: origin)
            compositions.append(comp)
        }
        let referencedImages = Set(layerRecords.filter { $0.integer("ty") == 2 }.compactMap { $0.string("refId") })
        for id in missingImages.subtracting(referencedImages).sorted() {
            warnings.append("The asset “\(id)” could not be imported as an image or precomposition.")
        }

        var project = Project()
        project.assets = imageAssets
        project.compositions = compositions
        let issues = project.validate()
        if issues.contains(where: { $0.severity == .error }) {
            let repaired = project.repaired()
            if repaired.project.validate().contains(where: { $0.severity == .error }) {
                throw PhasmaError("The Lottie animation could not be converted into a valid project.")
            }
            for issue in repaired.fixes { warnings.append(issue.message) }
            project = repaired.project
        }
        return LottieImport(compositionID: main.id, compositions: project.compositions, assets: project.assets,
                            warnings: warnings.messages)
    }

    private func duration(from start: Double, to end: Double) -> MediaTime {
        let clock = LottieClock(rate: rate, origin: start)
        guard let span = clock.time(end), span > .zero else { return rate.frameDuration }
        let frames = max(1, Int((end - start).rounded(.up)))
        return rate.time(ofFrame: frames)
    }

    private func populate(_ composition: inout Composition, from object: LottieObject, origin: Double) {
        let clock = LottieClock(rate: rate, origin: origin)
        let records = object["layers"] as? [Any] ?? []
        var layerIndex: [Int: Int] = [:], sourceIndex: [Int: Int] = [:]
        var layers: [Layer] = [], recordsForLayers: [(Int, LottieObject)] = []
        for (index, raw) in records.enumerated() {
            guard let record = raw as? LottieObject else {
                warnings.append("An invalid layer in “\(composition.name)” was left out.")
                continue
            }
            guard let layer = readLayer(record, composition: composition, clock: clock) else { continue }
            if let ind = record.integer("ind") {
                if layerIndex[ind] == nil { layerIndex[ind] = layers.count }
                else { warn(layer.name, "A duplicate layer index was ignored.") }
            }
            sourceIndex[index] = layers.count
            recordsForLayers.append((index, record))
            layers.append(layer)
        }

        var parents: [Int: Int] = [:], mattes: [Int: Int] = [:]
        for (index, entry) in recordsForLayers.enumerated() {
            let (original, record) = entry
            if let parent = record.integer("parent") {
                if let target = layerIndex[parent] { parents[index] = target }
                else { warn(layers[index].name, "Its missing parent link was left out.") }
            }
            if let type = record.integer("tt"), type != 0 {
                let provider = record.integer("tp").map { layerIndex[$0] } ?? sourceIndex[original - 1]
                if let target = provider, (1...4).contains(type) { mattes[index] = target }
                else { warn(layers[index].name, "Its missing or unsupported track matte was left out.") }
            }
        }
        for index in lottieCycleEdges(parents) {
            parents.removeValue(forKey: index)
            warn(layers[index].name, "A cyclic parent link was left out.")
        }
        for index in lottieCycleEdges(mattes) {
            mattes.removeValue(forKey: index)
            warn(layers[index].name, "A cyclic track matte was left out.")
        }
        for (index, target) in parents { layers[index].parentID = layers[target].id }
        for (index, target) in mattes {
            let type = recordsForLayers[index].1.integer("tt") ?? 1
            layers[index].matte = TrackMatte(layerID: layers[target].id, channel: type > 2 ? .luma : .alpha,
                                            isInverted: type == 2 || type == 4)
            layers[target].switches.isVisible = false
        }
        composition.layers = layers
        composition.markers = markers(object.objects("markers"), clock: clock, name: composition.name)
    }

    private func readLayer(_ object: LottieObject, composition: Composition, clock: LottieClock) -> Layer? {
        let type = object.integer("ty") ?? -1
        let name = object.string("nm") ?? "Layer \(object.integer("ind") ?? 0)"
        let notify: LottieWarning = { self.warn(name, $0) }
        let sourceStart = object.number("st") ?? 0
        let first = object.number("ip") ?? clock.origin
        let last = object.number("op") ?? clock.frame(composition.duration)
        guard let start = clock.time(sourceStart), let inPoint = clock.time(first), let outPoint = clock.time(last),
              outPoint > inPoint else { notify("The layer has an invalid time range and was left out."); return nil }
        let properties = LottiePropertyReader(clock: LottieClock(rate: rate, origin: sourceStart), warn: notify)
        let source: LayerSource
        var textOffset = Vec2.zero
        switch type {
        case 0:
            guard let ref = object.string("refId"), let id = nestedIDs[ref] else {
                notify("Its missing precomposition was left out."); return nil
            }
            guard addNesting(from: composition.id, to: id) else {
                notify("A cyclic precomposition reference was left out."); return nil
            }
            source = .precomp(compositionID: id)
        case 1:
            guard let size = LottieFile.size(object, width: "sw", height: "sh"),
                  let color = Self.color(object.string("sc")) else {
                notify("The solid has an invalid size or color and was left out."); return nil
            }
            source = .solid(SolidSource(color: color, size: size))
        case 2:
            guard let ref = object.string("refId"), let image = images[ref] else {
                notify("Its missing or unreadable image was left out."); return nil
            }
            source = .footage(assetID: image.id)
        case 3: source = .null
        case 4:
            let records = object.objects("shapes")
            let contents: [ShapeItem]
            if records.last?.string("ty") == "tr" {
                contents = properties.shapes([["ty": "gr", "nm": name, "it": records]])
            } else { contents = properties.shapes(records) }
            source = .shape(ShapeLayerData(contents: contents))
        case 5:
            let text = properties.text(object.object("t") ?? [:], fonts: fonts)
            textOffset = text.boxOffset
            source = .text(text.data)
        case 6: notify("The audio layer was left out."); return nil
        case 13: notify("The camera layer was left out."); return nil
        default: notify("The unsupported layer type \(type) was left out."); return nil
        }
        let is3D = object.flag("ddd")
        let ks = object.object("ks") ?? [:]
        let specs = LayerTransform.specs(is3D: is3D)
        func transform(_ id: String, _ key: String, alternative: String? = nil) -> AnimatedProperty {
            guard let spec = specs.first(where: { $0.id == id }) else { return .number(0) }
            return properties.read(ks[key] ?? alternative.flatMap { ks[$0] }, default: spec.makeProperty())
        }
        var mapping = LayerTransform()
        mapping.anchorPoint = lottieTranslatedAnchor(transform("anchorPoint", "a"), by: textOffset)
        if textOffset != .zero && mapping.anchorPoint.expression != nil {
            notify("The text box offset could not be applied to an anchor expression.")
        }
        let splitSource: LottieObject? = if let p = ks.object("p"), p.flag("s") {
            p
        } else if ks["p"] == nil, ["px", "py", "pz"].contains(where: { ks[$0] != nil }) {
            ks
        } else {
            nil
        }
        if let splitSource, let spec = specs.first(where: { $0.id == "position" }) {
            let defaults = spec.defaultValue.components ?? [0, 0, 0]
            let separated = properties.separatedPosition(splitSource, dimensions: is3D ? 3 : 2, defaults: defaults)
            let x = separated.x.base.number ?? 0, y = separated.y.base.number ?? 0, z = separated.z.base.number ?? 0
            mapping.position = AnimatedProperty(is3D ? .vec3(Vec3(x, y, z)) : .vec2(Vec2(x, y)), isSpatial: true)
            mapping.separatedPosition = separated
        } else { mapping.position = transform("position", "p") }
        mapping.scale = transform("scale", "s")
        mapping.rotation = transform("rotation", is3D ? "rz" : "r", alternative: is3D ? "r" : "rz")
        mapping.opacity = transform("opacity", "o")
        if is3D {
            mapping.orientation = transform("orientation", "or")
            mapping.xRotation = transform("xRotation", "rx")
            mapping.yRotation = transform("yRotation", "ry")
        }
        if ks["sk"] != nil || ks["sa"] != nil { notify("Layer skew was left out.") }
        var layer = Layer(name: name, source: source, startTime: start, inPoint: inPoint, outPoint: outPoint, transform: mapping)
        layer.switches.is3D = is3D
        layer.switches.isVisible = !object.flag("hd") && !object.flag("td")
        layer.switches.collapsesTransformations = object.flag("ct")
        if object.flag("ao") { notify("Auto-orientation was left out.") }
        if object["sr"] != nil {
            if let stretch = object.number("sr"), stretch != 0, (stretch * 100).isFinite, (1 / abs(stretch)).isFinite {
                layer.stretch = stretch * 100
            } else { notify("An invalid time stretch was replaced with 100 percent.") }
        }
        if let remap = object["tm"] {
            layer.isTimeRemapEnabled = true
            layer.timeRemap = properties.read(remap, default: .number(0))
        }
        let blend = object.integer("bm") ?? 0
        if lottieBlendModes.indices.contains(blend) { layer.blendMode = lottieBlendModes[blend] }
        else { notify("An unsupported blend mode was replaced with Normal.") }
        layer.masks = properties.masks(object.objects("masksProperties"))
        layer.effects = properties.effects(object.objects("ef"))
        layer.markers = markers(object.objects("markers"), clock: properties.clock, name: name)
        return layer
    }

    private func addNesting(from: UUID, to: UUID) -> Bool {
        if nesting[from]?.contains(to) == true { return true }
        var queue = [to], seen = Set<UUID>()
        while let next = queue.popLast() {
            if next == from { return false }
            if seen.insert(next).inserted, let edges = nesting[next] { queue.append(contentsOf: edges) }
        }
        nesting[from, default: []].insert(to)
        return true
    }

    private func markers(_ records: [LottieObject], clock: LottieClock, name: String) -> [Marker] {
        records.compactMap { object in
            guard let frame = object.number("tm"), let time = clock.time(frame),
                  let span = LottieClock(rate: rate).time(object.number("dr") ?? 0), span >= .zero else {
                warn(name, "An invalid marker was left out.")
                return nil
            }
            return Marker(time: time, duration: span, comment: object.string("cm") ?? "")
        }
    }

    private func warn(_ name: String, _ message: String) {
        warnings.append("“\(name)” — \(message)")
    }

    private static func color(_ text: String?) -> RGBAColor? {
        guard let text, text.first == "#", text.count == 7, let code = UInt32(text.dropFirst(), radix: 16) else { return nil }
        return RGBAColor(red: Double((code >> 16) & 255) / 255, green: Double((code >> 8) & 255) / 255, blue: Double(code & 255) / 255)
    }
}

private func lottieCycleEdges(_ edges: [Int: Int]) -> [Int] {
    var visited = Set<Int>(), rejected: [Int] = []
    for start in edges.keys.sorted() where !visited.contains(start) {
        var chain = Set<Int>()
        var next = start
        while !visited.contains(next), chain.insert(next).inserted, let target = edges[next] {
            if chain.contains(target) { rejected.append(next); break }
            next = target
        }
        visited.formUnion(chain)
    }
    return rejected
}

extension LottiePropertyReader {
    func masks(_ objects: [LottieObject]) -> [Mask] {
        objects.compactMap { object in
            let code = object.string("mode") ?? "a"
            guard let mode = lottieMaskModes[code] else { warn("A mask with an unknown mode was left out."); return nil }
            let path = read(object["pt"], default: AnimatedProperty(.path(.empty)))
            guard let base = path.base.path, !base.isEmpty || path.isAnimated || path.hasExpression else {
                warn("A mask with no usable path was left out.")
                return nil
            }
            var mask = Mask(name: object.string("nm") ?? "Mask", path: base, mode: mode, isInverted: object.flag("inv"))
            mask.path = path
            mask.opacity = read(object["o"], default: mask.opacity)
            mask.expansion = read(object["x"], default: mask.expansion)
            mask.feather = read(object["f"], default: mask.feather)
            return mask
        }
    }
}
