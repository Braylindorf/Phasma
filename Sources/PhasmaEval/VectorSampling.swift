import CoreText
import Dispatch
import Foundation
import PhasmaCore
import PhasmaVector

struct VectorLayerAddress: Hashable, Sendable {
    let composition: UUID
    let layer: UUID
}

enum PreparedVector: Sendable {
    case shape(VectorContent)
    case text(ContentKey, SampledText, missingFonts: [String])
}

private enum VectorCache {
    static let bounds = SharedLookup<ContentKey, Rect>(capacity: 4096)
    static let fonts = SharedLookup<String, Bool>(capacity: 512)
    static let staticSources = SharedLookup<LayerSource, PreparedVector>(capacity: 512)
    static let lists = SharedLookup<ContentKey, DrawList>(
        capacity: 512, budget: min(32 << 20, Int(ProcessInfo.processInfo.physicalMemory / 256)), cost: listSize
    )

    static let pressure: any DispatchSourceMemoryPressure = {
        let source = DispatchSource.makeMemoryPressureSource(eventMask: [.warning, .critical], queue: .global(qos: .utility))
        source.setEventHandler {
            lists.purge()
            bounds.purge()
            staticSources.purge()
            fonts.purge()
        }
        source.resume()
        return source
    }()

    private static func listSize(_ list: DrawList) -> Int {
        var countedImages: Set<ObjectIdentifier> = []
        func size(_ nodes: [DrawNode]) -> Int {
            nodes.reduce(nodes.count * MemoryLayout<DrawNode>.stride) { bytes, node in
                switch node {
                case .group(_, _, let children), .blurred(_, let children), .clipped(_, let children):
                    bytes + size(children)
                case .image(let image):
                    countedImages.insert(ObjectIdentifier(image.image)).inserted
                        ? bytes + image.image.bytesPerRow * image.image.height : bytes
                case .fill(let fill):
                    bytes + fill.path.contours.reduce(fill.path.contours.count * MemoryLayout<PathContour>.stride) {
                        $0 + $1.vertices.count * MemoryLayout<PathVertex>.stride
                    }
                }
            }
        }
        return MemoryLayout<DrawList>.stride + size(list.nodes)
    }
}

/// A bounds miss already needs the whole picture. Give that list directly to this plan, even
/// if it is too large for the shared list cache. A bounds hit leaves the render closure lazy.
func preparedTextContent(key: ContentKey, text: SampledText, rasterDensity: Double,
                         build: @escaping @Sendable (SampledText, Double) -> DrawList = VectorContents.drawList(text:rasterDensity:)) -> VectorContent {
    _ = VectorCache.pressure
    var rasterKey = key
    if rasterDensity != 1 {
        var hasher = ContentHasher()
        hasher.combine(key)
        hasher.combine(rasterDensity)
        rasterKey = hasher.finalize()
    }
    let listKey = rasterKey
    let list: @Sendable () -> DrawList = {
        VectorCache.lists.get(listKey) { build(text, rasterDensity) }
    }
    var built: DrawList?
    let bounds = VectorCache.bounds.get(key) {
        let picture = list()
        built = picture
        return picture.bounds
    }
    if let built { return VectorContent(key: key, bounds: bounds) { built } }
    return VectorContent(key: key, bounds: bounds, drawList: list)
}

extension Evaluator {
    /// Samples a text layer's mask and path options at composition time and returns
    /// its UTF-16 caret geometry in layer pixels, if the layer follows a usable path.
    public func pathTextEditingGeometry(of layerID: UUID, in compositionID: UUID, at time: MediaTime) -> TextPathEditingGeometry? {
        guard let comp = index.compositions[compositionID], let layer = index.layer(layerID, in: comp),
              let data = layer.source.text, data.pathOptions != nil else { return nil }
        let text = Evaluation(self).text(data, layer: layer, comp: compositionID, time: time)
        return TextLayout.pathEditingGeometry(for: text)
    }
}

extension Evaluation {
    func bounds(of layer: Layer, in composition: Composition, at time: MediaTime) -> Rect {
        if let content = vector(of: layer, in: composition, at: time) { return content.bounds }
        return layerBounds(evaluator.project.sourceSize(of: layer, in: composition))
    }

    func sourceRect(of layer: Layer, in composition: Composition, at time: MediaTime, includeExtents: Bool) -> Rect {
        if includeExtents, let data = layer.source.text,
           let box = sample(data.sourceText, path: .sourceText, layer: layer, in: composition.id, at: time).text?.boxSize,
           textPath(data, layer: layer, comp: composition.id, time: time) == nil {
            return Rect(x: 0, y: 0, width: box.x, height: box.y)
        }
        if !includeExtents, let shape = layer.source.shape {
            let items = shapes(shape.contents, under: PropertyPath(["contents"]), layer: layer, comp: composition.id, time: time)
            return VectorContents.bounds(shapes: items, at: layer.layerTime(at: time), includeStrokeExtents: false)
        }
        return bounds(of: layer, in: composition, at: time)
    }

    func vector(of layer: Layer, in composition: Composition, at time: MediaTime, rasterDensity: Double = 1) -> VectorContent? {
        guard layer.source.shape != nil || layer.source.text != nil else { return nil }
        let address = VectorLayerAddress(composition: composition.id, layer: layer.id)
        // Address only locates the layer in this immutable snapshot. Cross-snapshot reuse
        // requires equality of the source, and all pixel keys come from its sampled values.
        let prepared = evaluator.preparedVectors.get(address) {
            // A text effect's picture depends on the layer's effects and clock, which the source
            // alone doesn't fingerprint.
            guard isStaticVector(layer.source), !hasTextEffects(layer) else { return nil }
            return VectorCache.staticSources.get(layer.source) { prepareVector(layer, in: composition, at: time) }
        } ?? prepareVector(layer, in: composition, at: time)

        switch prepared {
        case .shape(let content):
            return content
        case .text(let key, let text, let missingFonts):
            for name in missingFonts {
                diagnostic(.missingFont, layer: layer, "“\(layer.name)” uses the missing font “\(name)”.")
            }
            if text.pathOptions != nil && text.animators.contains(where: { $0.clipID == TextAnimatorClip.originalLine }) {
                diagnostic(.unsupported, layer: layer, "“\(layer.name)” follows a path, so its original line clip is ignored.")
            }
            return preparedTextContent(key: key, text: text, rasterDensity: rasterDensity)
        }
    }

    /// Bounds travel misses animation inside the bounds. Check text values at the actual shutter
    /// times before any geometric probes, without shaping or building a draw list.
    func textChanges(_ layer: Layer, in composition: UUID, at times: [MediaTime]) -> Bool {
        guard let data = layer.source.text, !isStaticVector(layer.source) || hasTextEffects(layer), let first = times.first else { return false }
        let baseline = text(data, layer: layer, comp: composition, time: first)
        return times.dropFirst().contains { text(data, layer: layer, comp: composition, time: $0) != baseline }
    }

    private func prepareVector(_ layer: Layer, in composition: Composition, at time: MediaTime) -> PreparedVector {
        var hasher = ContentHasher()
        switch layer.source {
        case .shape(let data):
            let items = shapes(data.contents, under: PropertyPath(["contents"]), layer: layer, comp: composition.id, time: time)
            hasher.combine(1)
            hasher.combine(items)
            // Wiggle Paths moves with the layer's clock even when no property does: its time is
            // part of the picture, so it is part of the key.
            let layerTime = Self.wiggles(items) ? layer.layerTime(at: time) : .zero
            hasher.combine(layerTime)
            let key = hasher.finalize()
            let content = VectorContent(key: key, bounds: VectorCache.bounds.get(key) { VectorContents.bounds(shapes: items, at: layerTime) }) {
                _ = VectorCache.pressure
                return VectorCache.lists.get(key) { VectorContents.drawList(shapes: items, at: layerTime) }
            }
            return .shape(content)
        case .text(let data):
            let text = text(data, layer: layer, comp: composition.id, time: time)
            hasher.combine(2)
            hasher.combine(text)
            return .text(hasher.finalize(), text, missingFonts: missingFonts(in: text.document))
        default:
            return .shape(VectorContent(key: .empty, bounds: .zero) { .empty })
        }
    }

    /// True when the sampled tree holds a Wiggle Paths item that changes over time.
    private static func wiggles(_ items: [SampledShapeItem]) -> Bool {
        items.contains { ($0.type == .wigglePaths && $0.number("wigglesPerSecond") != 0 && $0.number("size") != 0) || wiggles($0.items) }
    }

    func hasTextEffects(_ layer: Layer) -> Bool {
        layer.source.text != nil && layer.effects.contains { TextEffects.definition(for: $0.typeID) != nil }
    }

    /// The paths an effect with a `contourInput` asked for, in layer pixels, or nil when the chosen
    /// source has none (see `EffectContourInput` for the three sources).
    func contours(of layer: Layer, in composition: Composition, at time: MediaTime, source: Int, lineStart: Vec2, lineEnd: Vec2) -> BezierPath? {
        let path: BezierPath
        switch source {
        case 1:
            path = BezierPath(contours: layer.masks.flatMap { mask in
                sample(mask.path, path: PropertyPath(["masks"]).appending(mask.id).appending("path"), layer: layer, in: composition.id, at: time)
                    .path?.contours ?? []
            })
        case 2:
            path = BezierPath(vertices: [PathVertex(lineStart), PathVertex(lineEnd)], isClosed: false)
        default:
            switch layer.source {
            case .text(let data):
                path = VectorContents.contours(text: text(data, layer: layer, comp: composition.id, time: time))
            case .shape(let data):
                let items = shapes(data.contents, under: PropertyPath(["contents"]), layer: layer, comp: composition.id, time: time)
                path = VectorContents.contours(shapes: items, at: layer.layerTime(at: time))
            default:
                return nil
            }
        }
        return path.isEmpty ? nil : path
    }

    private func isStaticVector(_ source: LayerSource) -> Bool {
        func constant(_ property: AnimatedProperty) -> Bool {
            property.keyframes.count <= 1 && property.expression?.isEnabled != true
        }
        func staticItems(_ items: [ShapeItem]) -> Bool {
            items.allSatisfy { !$0.isEnabled || ($0.type != .wigglePaths && $0.properties.values.allSatisfy(constant) && staticItems($0.items)) }
        }
        switch source {
        case .shape(let shape):
            return staticItems(shape.contents)
        case .text(let text):
            // Text on a path reads a mask, which the source alone doesn't fingerprint.
            // A sequence or wiggly selector moves with the layer's clock and its in and out points
            // even when every property is constant, and the source alone doesn't fingerprint those.
            return text.pathOptions == nil && constant(text.sourceText)
                && (text.outline?.properties.values.allSatisfy(constant) ?? true)
                && text.animators.allSatisfy {
                    !$0.isEnabled || ($0.properties.values.allSatisfy(constant) &&
                        $0.selectors.allSatisfy { $0.kindID == TextSelectorKind.range && $0.properties.values.allSatisfy(constant) })
                }
        default:
            return false
        }
    }

    private func missingFonts(in document: TextDocument) -> [String] {
        guard !document.text.isEmpty else { return [] }
        let names = Set([document.style.fontName] + document.runs.map { $0.style.fontName })
        return names.sorted().filter { name in
            !VectorCache.fonts.get(name) {
                let font = CTFontCreateWithName(name as CFString, 12, nil)
                return [CTFontCopyPostScriptName(font), CTFontCopyFullName(font), CTFontCopyFamilyName(font)]
                    .contains { ($0 as String).caseInsensitiveCompare(name) == .orderedSame }
            }
        }
    }

    private func shapes(_ items: [ShapeItem], under base: PropertyPath, layer: Layer, comp: UUID,
                        time: MediaTime) -> [SampledShapeItem] {
        items.compactMap { item in
            guard item.isEnabled else { return nil }
            let path = base.appending(item.id)
            var values: [String: PropertyValue] = [:]
            for spec in item.type.specs {
                let property = item.properties[spec.id] ?? spec.makeProperty()
                values[spec.id] = sample(property, path: path.appending(spec.id), layer: layer, in: comp, at: time)
            }
            return SampledShapeItem(id: item.id, type: item.type, values: values,
                                    items: shapes(item.items, under: path, layer: layer, comp: comp, time: time))
        }
    }

    fileprivate func text(_ data: TextLayerData, layer: Layer, comp: UUID, time: MediaTime) -> SampledText {
        let document = sample(data.sourceText, path: .sourceText, layer: layer, in: comp, at: time).text ?? TextDocument()
        let layerTime = layer.layerTime(at: time)
        // `stored` animators are the layer's own: their properties are sampled (keyframes, then
        // expressions) at their paths. A text effect's animators are built from its sampled
        // parameters and are constants: their base values are the values.
        func sampled(_ animator: TextAnimator, stored: Bool) -> SampledTextAnimator? {
            // An animator whose selectors are all from a newer version affects nothing.
            guard animator.isEnabled, !animator.hasOnlyUnsupportedSelectors else { return nil }
            let base = PropertyPath(["text", "animators"]).appending(animator.id)
            func value(_ property: AnimatedProperty, _ path: PropertyPath) -> PropertyValue {
                stored ? sample(property, path: path, layer: layer, in: comp, at: time) : property.base
            }
            var values: [String: PropertyValue] = [:]
            for spec in TextAnimator.specs {
                guard let property = animator.properties[spec.id] else { continue }
                values[spec.id] = value(property, base.appending(spec.id))
            }
            let selectors = animator.selectors.filter(\.isSupported).map { selector in
                let path = base.appending("selectors").appending(selector.id)
                var values: [String: PropertyValue] = [:]
                for spec in selector.specs {
                    let property = selector.properties[spec.id] ?? spec.makeProperty()
                    values[spec.id] = value(property, path.appending(spec.id))
                }
                var sampled = SampledTextAnimator.Selector(unit: selector.unit, shape: selector.shape,
                                                           randomizeOrder: selector.randomizeOrder, values: values)
                sampled.kindID = selector.kindID
                sampled.modeID = selector.modeID
                switch selector.kindID {
                case TextSelectorKind.sequence:
                    sampled.orderID = selector.orderID
                    sampled.responseID = selector.responseID
                    sampled.polarityID = selector.polarityID
                    let frame = evaluator.index.compositions[comp]?.frameRate.frameDuration ?? .zero
                    sampled.progress = TextSequenceMath.progress(
                        selector.timing ?? TextSequenceTiming(), polarityID: selector.polarityID, layerTime: layerTime,
                        inPoint: layer.inPoint - layer.startTime, lastFrame: layer.outPoint - frame - layer.startTime,
                        manualProgress: (values["progress"]?.number ?? 0) / 100)
                    // The progress is resolved: the stored property is not part of the picture.
                    sampled.values["progress"] = nil
                case TextSelectorKind.wiggly:
                    sampled.time = (values["wigglesPerSecond"]?.number ?? 0) == 0 ? 0 : layerTime.seconds
                default:
                    break
                }
                return sampled
            }
            var sampled = SampledTextAnimator(selectors: selectors, values: values)
            sampled.groupingID = animator.groupingID
            sampled.clipID = animator.clipID
            return sampled
        }
        var animators = data.animators.compactMap { sampled($0, stored: true) }
        // Text effects (`EffectKind.text`), in their order in the layer's effect list, after the
        // layer's own animators.
        if layer.switches.effectsEnabled {
            for effect in layer.effects where effect.isEnabled {
                guard let definition = TextEffects.definition(for: effect.typeID) else { continue }
                let base = PropertyPath(["effects"]).appending(effect.id)
                var values: [String: PropertyValue] = [:]
                for spec in definition.descriptor.parameters {
                    let property = effect.params[spec.id] ?? spec.makeProperty()
                    values[spec.id] = sample(property, path: base.appending(spec.id), layer: layer, in: comp, at: time)
                }
                animators += definition.animators(values).compactMap { sampled($0, stored: false) }
            }
        }
        var outline: [String: PropertyValue]?
        if let appearance = data.outline {
            var values: [String: PropertyValue] = [:]
            for spec in TextOutlineAppearance.specs {
                let property = appearance.properties[spec.id] ?? spec.makeProperty()
                values[spec.id] = sample(property, path: PropertyPath(["text", "outline", spec.id]), layer: layer, in: comp, at: time)
            }
            outline = values
        }
        var text = SampledText(document: document, animators: animators, pathOptions: textPath(data, layer: layer, comp: comp, time: time))
        text.outline = outline
        return text
    }

    private func textPath(_ data: TextLayerData, layer: Layer, comp: UUID, time: MediaTime) -> SampledTextPath? {
        guard let options = data.pathOptions, let mask = layer.masks.first(where: { $0.id == options.maskID }) else { return nil }
        let maskPath = PropertyPath(["masks"]).appending(mask.id).appending("path")
        guard let outline = sample(mask.path, path: maskPath, layer: layer, in: comp, at: time).path, !outline.isEmpty else { return nil }
        let base = PropertyPath(["text", "pathOptions"])
        func margin(_ id: String) -> Double {
            options.property(id).map { sample($0, path: base.appending(id), layer: layer, in: comp, at: time).number ?? 0 } ?? 0
        }
        return SampledTextPath(path: outline, firstMargin: margin("firstMargin"), lastMargin: margin("lastMargin"),
                               perpendicular: options.isPerpendicular, reversed: options.isReversed,
                               forceAlignment: options.forcesAlignment)
    }
}

func layerBounds(_ size: PixelSize) -> Rect {
    Rect(x: 0, y: 0, width: Double(size.width), height: Double(size.height))
}
