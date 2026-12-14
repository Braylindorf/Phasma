import Foundation
import PhasmaCore
import PhasmaVector
import simd

extension Evaluation {
    func frame(_ composition: Composition, _ request: RenderRequest, ancestors: [UUID] = [],
               inheritedShutter: [MediaTime]? = nil) -> FramePlan {
        FramePlanner(evaluation: self, composition: composition, request: request, ancestors: ancestors,
                     inheritedShutter: inheritedShutter).plan()
    }
}

private struct DraftSample {
    var sample: LayerSample
    var sourceKey: ContentKey
}

private struct DraftLayer {
    var layer: PlannedLayer
    /// Fingerprints the isolated picture, including the layer's own track matte.
    var isolatedKeys: [ContentKey]
}

private final class FramePlanner {
    let evaluation: Evaluation
    let composition: Composition
    let request: RenderRequest
    let ancestors: [UUID]
    let inheritedShutter: [MediaTime]?
    let solo: Bool
    var schedule: [MediaTime] = []
    var drafts: [[DraftSample]?]
    var draws: [Bool]
    var resolved: [DraftLayer?]
    var dependencies: [[Int]]
    var containsInheritedBlur = false
    var camera: PlannedCamera?
    var cameraSamples: [PlannedCamera]?
    let diagnosticStart: Int

    init(evaluation: Evaluation, composition: Composition, request: RenderRequest, ancestors: [UUID],
         inheritedShutter: [MediaTime]?) {
        self.evaluation = evaluation
        diagnosticStart = evaluation.diagnosticCursor
        self.composition = composition
        self.request = request
        self.ancestors = ancestors
        self.inheritedShutter = inheritedShutter
        solo = composition.layers.contains { $0.switches.isSolo }
        drafts = Array(repeating: nil, count: composition.layers.count)
        draws = Array(repeating: false, count: composition.layers.count)
        resolved = Array(repeating: nil, count: composition.layers.count)
        dependencies = Array(repeating: [], count: composition.layers.count)
    }

    func plan() -> FramePlan {
        schedule = shutter()
        let bottomFirst = composition.layers.indices.reversed()
        var work: [Int] = []
        work.reserveCapacity(composition.layers.count)
        for i in bottomFirst {
            let layer = composition.layers[i]
            guard shown(layer, at: request.time) else { continue }
            guard layer.source.hasPicture else { continue }
            if case .footage(let id) = layer.source {
                if let asset = evaluation.index.assets[id] {
                    guard asset.hasVideo else { continue }
                } else {
                    missingFootage(layer)
                    continue
                }
            }
            draws[i] = true
            work.append(i)
        }

        var cursor = 0
        while cursor < work.count {
            let i = work[cursor]
            cursor += 1
            guard drafts[i] == nil else { continue }
            let layer = composition.layers[i]
            let times = blurs(layer) ? schedule : [request.time]
            let samples = times.map { sample(layer, at: $0, usesShutter: blurs(layer)) }
            drafts[i] = samples
            if samples.allSatisfy({ !$0.sample.isActive }) { draws[i] = false }
            var inputs: Set<Int> = []
            if let provider = layer.matte.flatMap({ position($0.layerID) }) { inputs.insert(provider) }
            for draft in samples {
                for effect in draft.sample.effects {
                    for value in effect.params.values {
                        if let provider = value.layerID.flatMap(position) { inputs.insert(provider) }
                    }
                }
            }
            dependencies[i] = inputs.sorted()
            for provider in dependencies[i] where drafts[provider] == nil { work.append(provider) }
        }

        // Index only layers reachable from a stack contributor. An inactive provider is retained
        // so inverted mattes and effect inputs can read it as zero coverage.
        var required = Array(repeating: false, count: composition.layers.count)
        work = bottomFirst.filter { draws[$0] }
        while let i = work.popLast() {
            guard !required[i] else { continue }
            required[i] = true
            work.append(contentsOf: dependencies[i])
        }
        let chosen = bottomFirst.filter { required[$0] }
        var planIndex = Array(repeating: -1, count: composition.layers.count)
        for (i, modelIndex) in chosen.enumerated() { planIndex[modelIndex] = i }

        if chosen.contains(where: { composition.layers[$0].switches.is3D }) {
            let includesGuides = request.intent != .final && ancestors.isEmpty
            camera = evaluation.plannedCamera(in: composition, at: request.time, includesGuides: includesGuides)
            // A camera that changes while the shutter is open blurs the 3D layers that blur: each
            // of their samples is drawn through the camera at its own shutter time.
            if let first = schedule.first, let last = schedule.last, first < last, let camera,
               chosen.contains(where: { composition.layers[$0].switches.is3D && blurs(composition.layers[$0]) }),
               cameraCanChange(from: min(first, request.time), through: max(last, request.time)) {
                let samples = schedule.map {
                    evaluation.plannedCamera(in: composition, at: $0, includesGuides: includesGuides, frameTime: request.time)
                }
                if samples.contains(where: { $0 != camera }) { cameraSamples = samples }
            }
        }

        resolve(chosen, indices: planIndex)
        var layers: [PlannedLayer] = []
        layers.reserveCapacity(chosen.count)
        var key = ContentHasher()
        key.combine(composition.size)
        key.combine(request.scale)
        if let cap = request.shutterSampleLimit {
            key.combine("playback shutter cap")
            key.combine(cap)
        }
        key.combine(composition.blendDomain.rawValue)
        key.combine(request.region != nil)
        if let region = request.region { key.combine(region) }
        if let camera { key.combine(camera.viewProjection) }
        for i in chosen {
            guard let item = resolved[i] else { continue }
            let layer = item.layer
            layers.append(layer)
            guard layer.drawsInStack else { continue }
            key.combine(layer.isAdjustment)
            key.combine(layer.blendMode.rawValue)
            key.combine(layer.preservesTransparency)
            key.combine(layer.is3D)
            if layer.is3D {
                // The anchor decides the painting order inside a group of 3D layers.
                for sample in layer.samples where sample.isActive {
                    key.combine(sample.anchor.x)
                    key.combine(sample.anchor.y)
                    key.combine(sample.anchor.z)
                }
            }
            combineSamples(item.isolatedKeys, into: &key)
        }
        if !containsInheritedBlur && !chosen.contains(where: { blurs(composition.layers[$0]) }) {
            schedule = [request.time]
        }
        var plan = FramePlan(compositionID: composition.id, request: request, size: composition.size, frameRate: composition.frameRate,
                         blendDomain: composition.blendDomain, backgroundColor: composition.backgroundColor, layers: layers,
                         shutter: schedule, key: key.finalize(), diagnostics: evaluation.diagnostics(since: diagnosticStart))
        plan.camera = camera
        plan.cameraSamples = schedule.count > 1 ? cameraSamples : nil
        return plan
    }

    private func position(_ id: UUID) -> Int? {
        evaluation.index.position(id, in: composition)
    }

    private func shown(_ layer: Layer, at time: MediaTime) -> Bool {
        layer.switches.isVisible && layer.isActive(at: time) && (!solo || layer.switches.isSolo) &&
            (!layer.switches.isGuide || (request.intent != .final && ancestors.isEmpty))
    }

    private func blurs(_ layer: Layer) -> Bool {
        composition.motionBlurEnabled && layer.switches.hasMotionBlur && request.allowsMotionBlur && request.intent != .interactive
    }

    private func shutter() -> [MediaTime] {
        guard request.allowsMotionBlur, request.intent != .interactive else { return [request.time] }
        if let inheritedShutter { return inheritedShutter }
        let settings = composition.motionBlur
        guard settings.shutterAngle > 0, settings.shutterAngle.isFinite, settings.shutterPhase.isFinite else { return [request.time] }
        let candidates = composition.layers.filter { blurs($0) && $0.source.hasPicture }
        let nestedBlur = composition.layers.contains { layer in
            shown(layer, at: request.time) && layer.source.compositionID.map { nestedHasBlur($0, visited: [composition.id]) } == true
        }
        func at(_ openDegrees: Double) -> MediaTime {
            let fraction = (settings.shutterPhase + openDegrees) / 360
            return request.time + scaledTime(composition.frameRate.frameDuration, by: fraction)
        }
        let cameraCanBlur = composition.motionBlurEnabled && composition.layers.contains {
            $0.switches.is3D && $0.source.hasPicture
        } && cameraCanChange(from: min(at(0), request.time), through: max(at(settings.shutterAngle), request.time))
        guard !candidates.isEmpty || nestedBlur || cameraCanBlur else { return [request.time] }
        let full = max(1, settings.samplesPerFrame)
        func samples(_ count: Int) -> [MediaTime] {
            (0..<count).map { at(settings.shutterAngle * (Double($0) + 0.5) / Double(count)) }
        }
        guard let limit = request.shutterSampleLimit else { return samples(full) }
        let cap = min(full, max(1, limit))
        guard cap > 1 else { return [request.time] }
        if nestedBlur || cameraCanBlur { return samples(cap) }
        let times = [at(0), at(settings.shutterAngle / 4), at(settings.shutterAngle / 2),
                     at(settings.shutterAngle * 0.75), at(settings.shutterAngle)]
        var travel = 0.0
        var appearance = false
        for layer in candidates where layer.isActive(at: request.time) {
            guard let estimate = motion(of: layer, at: times) else { return samples(cap) }
            travel = max(travel, estimate.travel)
            appearance = appearance || estimate.appearance
        }
        guard travel > 0 || appearance else { return [request.time] }
        let intervals = min(Double(cap - 1), ceil(travel / 2))
        return samples(min(cap, max(appearance ? 4 : 2, 1 + Int(intervals))))
    }

    private func motion(of layer: Layer, at times: [MediaTime]) -> (travel: Double, appearance: Bool)? {
        // The probes estimate geometric motion. Changes with no reliable screen-space bound
        // (including effects that read another layer) get the capped schedule directly.
        func varies(_ property: AnimatedProperty, of node: Layer) -> Bool {
            if property.expression?.isEnabled == true { return true }
            guard property.keyframes.count > 1, let first = times.first, let last = times.last else { return false }
            let start = node.layerTime(at: first), end = node.layerTime(at: last)
            return end > property.keyframes[0].time && start < property.keyframes[property.keyframes.count - 1].time
        }
        func changes(_ properties: [AnimatedProperty]) -> Bool {
            properties.contains { varies($0, of: layer) }
        }
        func unknownTransform(_ node: Layer) -> Bool {
            let t = node.transform
            let position = t.separatedPosition.map { [$0.x, $0.y, $0.z] } ?? [t.position]
            return (position + [t.anchorPoint, t.scale, t.rotation, t.orientation, t.xRotation, t.yRotation, t.opacity])
                .contains { $0.expression?.isEnabled == true }
        }
        var parent: Layer? = layer
        var remaining = composition.layers.count
        while let node = parent, remaining > 0 {
            if unknownTransform(node) { return nil }
            parent = node.parentID.flatMap { evaluation.index.layer($0, in: composition) }
            remaining -= 1
        }
        if layer.switches.effectsEnabled, layer.effects.contains(where: { effect in
            guard effect.isEnabled, let descriptor = EffectCatalog.descriptor(for: effect.typeID), descriptor.kind == .picture else { return false }
            return descriptor.usesTime || changes(Array(effect.params.values)) || effect.params.values.contains {
                $0.value(at: layer.layerTime(at: request.time)).layerID != nil
            }
        }) { return nil }
        func shapeChanges(_ items: [ShapeItem]) -> Bool {
            items.contains { $0.isEnabled && ($0.type == .wigglePaths || changes(Array($0.properties.values)) || shapeChanges($0.items)) }
        }
        if let shape = layer.source.shape, shapeChanges(shape.contents) { return nil }
        let opacity = times.map { evaluation.sample(layer.transform.opacity, path: .opacity, layer: layer, in: composition.id, at: $0) }
        let world = times.map { time in
            let matrix = evaluation.matrix(layer, in: composition, at: time)
            if layer.switches.is3D {
                return evaluation.plannedCamera(in: composition, at: time, includesGuides: request.intent != .final && ancestors.isEmpty,
                                                frameTime: request.time).viewProjection * matrix
            }
            return matrix
        }
        var maskTravel = 0.0
        var maskAppearance = false
        for mask in layer.masks where mask.mode != .none {
            if mask.path.expression?.isEnabled == true || changes([mask.feather, mask.expansion]) { return nil }
            maskAppearance = maskAppearance || changes([mask.opacity])
            guard changes([mask.path]) else { continue }
            let paths = times.map { mask.path.value(at: layer.layerTime(at: $0)).path ?? .empty }
            guard world.allSatisfy(\.isAffine2D), let first = paths.first,
                  paths.allSatisfy({ $0.canInterpolate(with: first) }) else { return nil }
            var distance = 0.0
            for i in 1..<paths.count {
                var step = 0.0
                for (previous, next) in zip(paths[i - 1].contours, paths[i].contours) {
                    for (a, b) in zip(previous.vertices, next.vertices) {
                        // A cubic lies in the convex hull of its control points. At the same
                        // curve parameter, its displacement is bounded by the largest one here.
                        let before = [a.point, a.point + a.inTangent, a.point + a.outTangent]
                        let after = [b.point, b.point + b.inTangent, b.point + b.outTangent]
                        for (p, q) in zip(before, after) {
                            let delta = simd_length(world[i].apply(q) - world[i - 1].apply(p))
                            guard delta.isFinite else { return nil }
                            step = max(step, delta)
                        }
                    }
                }
                distance += step
            }
            maskTravel = max(maskTravel, distance * request.scale)
        }
        if let text = layer.source.text {
            if changes([text.sourceText]) { return nil }
            if text.animators.contains(where: { animator in
                animator.isEnabled && (animator.properties.values.contains { $0.expression?.isEnabled == true } ||
                    animator.selectors.contains { $0.properties.values.contains { $0.expression?.isEnabled == true } })
            }) || text.outline?.properties.values.contains(where: { $0.expression?.isEnabled == true }) == true { return nil }
            if let path = text.pathOptions,
               (path.properties.values.contains { $0.expression?.isEnabled == true } ||
                layer.masks.first(where: { $0.id == path.maskID })?.path.expression?.isEnabled == true) { return nil }
            guard let estimate = TextMotionEstimate.measure(times.indices.map { i in
                .init(text: motionText(text, layer: layer, at: times[i]), transform: world[i], opacity: opacity[i].number ?? 100)
            }, scale: request.scale) else { return nil }
            return (max(maskTravel, estimate.travel), maskAppearance || estimate.appearanceChanged)
        }
        let appearance = maskAppearance || opacity.dropFirst().contains { $0 != opacity[0] }
        guard let first = world.first, world.contains(where: { $0 != first }) else { return (maskTravel, appearance) }
        // Static shape ink needs one bounds query. Other sources have fixed dimensions during
        // the shutter because media and nested composition clocks are frozen at the frame time.
        let bounds = layer.source.shape == nil ? layerBounds(evaluation.evaluator.project.sourceSize(of: layer, in: composition))
            : evaluation.bounds(of: layer, in: composition, at: request.time)
        let corners = [Vec2(bounds.minX, bounds.minY), Vec2(bounds.minX, bounds.maxY),
                       Vec2(bounds.maxX, bounds.minY), Vec2(bounds.maxX, bounds.maxY)]
        let travel = corners.map { point in
            zip(world, world.dropFirst()).reduce(0.0) { $0 + simd_length($1.1.apply(point) - $1.0.apply(point)) }
        }.max() ?? 0
        return travel.isFinite ? (max(maskTravel, travel * request.scale), appearance) : nil
    }

    private func motionText(_ data: TextLayerData, layer: Layer, at time: MediaTime) -> SampledText {
        func read(_ property: AnimatedProperty, _ path: PropertyPath) -> PropertyValue {
            evaluation.sample(property, path: path, layer: layer, in: composition.id, at: time)
        }
        let document = read(data.sourceText, .sourceText).text ?? TextDocument()
        let layerTime = layer.layerTime(at: time)
        let animators = data.animators.compactMap { animator -> SampledTextAnimator? in
            guard animator.isEnabled, !animator.hasOnlyUnsupportedSelectors else { return nil }
            let base = PropertyPath(["text", "animators"]).appending(animator.id)
            let values = Dictionary(uniqueKeysWithValues: TextAnimator.specs.compactMap { spec -> (String, PropertyValue)? in
                animator.properties[spec.id].map { (spec.id, read($0, base.appending(spec.id))) }
            })
            let selectors = animator.selectors.filter(\.isSupported).map { selector in
                let path = base.appending("selectors").appending(selector.id)
                let values = Dictionary(uniqueKeysWithValues: selector.specs.map { spec in
                    (spec.id, read(selector.properties[spec.id] ?? spec.makeProperty(), path.appending(spec.id)))
                })
                var sampled = SampledTextAnimator.Selector(unit: selector.unit, shape: selector.shape,
                                                           randomizeOrder: selector.randomizeOrder, values: values)
                sampled.kindID = selector.kindID
                sampled.modeID = selector.modeID
                if selector.kindID == TextSelectorKind.sequence {
                    sampled.orderID = selector.orderID
                    sampled.responseID = selector.responseID
                    sampled.polarityID = selector.polarityID
                    sampled.progress = TextSequenceMath.progress(
                        selector.timing ?? TextSequenceTiming(), polarityID: selector.polarityID, layerTime: layerTime,
                        inPoint: layer.inPoint - layer.startTime, lastFrame: layer.outPoint - composition.frameRate.frameDuration - layer.startTime,
                        manualProgress: (values["progress"]?.number ?? 0) / 100)
                    sampled.values["progress"] = nil
                } else if selector.kindID == TextSelectorKind.wiggly, (values["wigglesPerSecond"]?.number ?? 0) != 0 {
                    sampled.time = layerTime.seconds
                }
                return sampled
            }
            var sampled = SampledTextAnimator(selectors: selectors, values: values)
            sampled.groupingID = animator.groupingID
            sampled.clipID = animator.clipID
            return sampled
        }
        var path: SampledTextPath?
        if let options = data.pathOptions, let mask = layer.masks.first(where: { $0.id == options.maskID }),
           let outline = read(mask.path, PropertyPath(["masks"]).appending(mask.id).appending("path")).path, !outline.isEmpty {
            func margin(_ id: String) -> Double {
                options.property(id).map { read($0, PropertyPath(["text", "pathOptions", id])).number ?? 0 } ?? 0
            }
            path = SampledTextPath(path: outline, firstMargin: margin("firstMargin"), lastMargin: margin("lastMargin"),
                                   perpendicular: options.isPerpendicular, reversed: options.isReversed,
                                   forceAlignment: options.forcesAlignment)
        }
        var sample = SampledText(document: document, animators: animators, pathOptions: path)
        sample.outline = data.outline.map { outline in
            Dictionary(uniqueKeysWithValues: TextOutlineAppearance.specs.map { spec in
                (spec.id, read(outline.properties[spec.id] ?? spec.makeProperty(), PropertyPath(["text", "outline", spec.id])))
            })
        }
        return sample
    }

    private func cameraCanChange(from start: MediaTime, through end: MediaTime) -> Bool {
        let includesGuides = request.intent != .final && ancestors.isEmpty
        func animated(_ property: AnimatedProperty) -> Bool {
            property.keyframes.count > 1 || property.expression?.isEnabled == true
        }
        for layer in composition.layers {
            guard let camera = layer.source.camera, layer.switches.isVisible, (!solo || layer.switches.isSolo),
                  (includesGuides || !layer.switches.isGuide), layer.inPoint <= end, layer.outPoint > start else { continue }
            if layer.inPoint > start || layer.outPoint <= end { return true }
            if camera.properties["zoom"].map(animated) == true ||
                (camera.isTwoNode && camera.properties["pointOfInterest"].map(animated) == true) { return true }
            var current: Layer? = layer
            var remaining = composition.layers.count
            while let node = current, remaining > 0 {
                let t = node.transform
                let positionProperties = t.separatedPosition.map {
                    node.switches.is3D || node.source.camera != nil ? [$0.x, $0.y, $0.z] : [$0.x, $0.y]
                } ?? [t.position]
                if ([t.anchorPoint, t.scale, t.rotation, t.orientation, t.xRotation, t.yRotation] + positionProperties).contains(where: animated) {
                    return true
                }
                current = node.parentID.flatMap { evaluation.index.layer($0, in: composition) }
                remaining -= 1
            }
        }
        return false
    }

    private func nestedHasBlur(_ id: UUID, visited: [UUID]) -> Bool {
        guard visited.count < Evaluation.maxNesting, !visited.contains(id), let child = evaluation.index.compositions[id] else { return false }
        return child.layers.contains { layer in
            (child.motionBlurEnabled && layer.switches.hasMotionBlur && layer.source.hasPicture) ||
                layer.source.compositionID.map { nestedHasBlur($0, visited: visited + [id]) } == true
        }
    }

    private func missingFootage(_ layer: Layer) {
        evaluation.diagnostic(.missingMedia, layer: layer, "“\(layer.name)” uses a file that isn't in the project.")
    }

    private func sample(_ layer: Layer, at time: MediaTime, usesShutter: Bool) -> DraftSample {
        func read(_ property: AnimatedProperty, _ path: PropertyPath) -> PropertyValue {
            evaluation.sample(property, path: path, layer: layer, in: composition.id, at: time)
        }
        let inactive = DraftSample(sample: LayerSample(isActive: false, content: .none, bounds: .zero,
                                                      layerTime: layer.layerTime(at: time)), sourceKey: .empty)
        // The shutter samples motion, not the layer's range or its source's clock: in and out points
        // are whole frames, and a blurred layer shows the footage frame or nested frame of the
        // frame's own time at every shutter time (as After Effects does). Sampling those per
        // shutter time would half-expose a layer on its first frame and ghost the previous video
        // frame into every blurred one.
        let planTime = usesShutter ? request.time : time
        guard layer.isActive(at: planTime), layer.source.hasPicture else { return inactive }
        var source = ContentHasher()
        let content: PlannedContent
        let bounds: Rect
        switch layer.source {
        case .footage(let id):
            guard let asset = evaluation.index.assets[id] else {
                missingFootage(layer)
                return inactive
            }
            guard let video = asset.info.video else { return inactive }
            bounds = layerBounds(video.displaySize)
            content = footageContent(asset, video: video, layer: layer, at: planTime, key: &source)
        case .solid(let solid):
            content = .solid(solid.color, size: solid.size)
            bounds = layerBounds(solid.size)
            source.combine(2)
            source.combine(solid.color)
            source.combine(solid.size)
        case .shape, .text:
            guard let vector = evaluation.vector(of: layer, in: composition, at: time, rasterDensity: request.scale) else { return inactive }
            content = .vector(vector)
            bounds = vector.bounds
            source.combine(3)
            source.combine(vector.key)
        case .precomp(let id):
            guard let child = evaluation.index.compositions[id] else {
                evaluation.diagnostic(.missingMedia, layer: layer, "“\(layer.name)” shows a composition that isn't in the project.")
                return inactive
            }
            guard ancestors.count + 1 < Evaluation.maxNesting, id != composition.id, !ancestors.contains(id) else {
                evaluation.diagnostic(.cycle, layer: layer, "“\(layer.name)” shows a cyclic or too deeply nested composition.")
                return inactive
            }
            func mapped(_ time: MediaTime) -> MediaTime {
                let end = layer.stretch < 0 ? max(.zero, child.duration - MediaTime(ticks: 1)) : child.duration
                return evaluation.sourceTime(layer, in: composition, at: time, duration: end)
            }
            var inner = request
            inner.time = mapped(planTime)
            inner.region = nil
            guard inner.time >= .zero, inner.time < child.duration else { return inactive }
            // When the enclosing layer blurs, every outer sample shows the child's frame at the
            // frame's time. Otherwise the child can blur its own layers over the mapped schedule.
            let childShutter = usesShutter || schedule.count == 1 ? [inner.time] : schedule.map(mapped).sorted()
            let childPlan = evaluation.frame(child, inner, ancestors: ancestors + [composition.id], inheritedShutter: childShutter)
            containsInheritedBlur = containsInheritedBlur || childPlan.shutter.count > 1
            content = .composition(childPlan)
            bounds = layerBounds(child.size)
            source.combine(4)
            source.combine(childPlan.key)
        case .camera, .null:
            return inactive
        }

        let masks = layer.masks.compactMap { mask -> PlannedMask? in
            guard mask.mode != .none else { return nil }
            let base = PropertyPath(["masks"]).appending(mask.id)
            return PlannedMask(path: read(mask.path, base.appending("path")).path ?? .empty, mode: mask.mode, isInverted: mask.isInverted,
                               feather: read(mask.feather, base.appending("feather")).vec2 ?? .zero,
                               opacity: opacity(read(mask.opacity, base.appending("opacity"))),
                               expansion: read(mask.expansion, base.appending("expansion")).number ?? 0)
        }
        let layerTime = layer.layerTime(at: time)
        let effects: [PlannedEffect] = layer.switches.effectsEnabled ? layer.effects.compactMap { effect in
            guard effect.isEnabled else { return nil }
            guard let descriptor = EffectCatalog.descriptor(for: effect.typeID) else {
                evaluation.diagnostic(.unknownEffect, layer: layer, "“\(layer.name)” uses an unknown effect (\(effect.typeID)).")
                return nil
            }
            guard descriptor.kind == .picture else { return nil }
            let base = PropertyPath(["effects"]).appending(effect.id)
            var params: [String: PropertyValue] = [:]
            for spec in descriptor.parameters {
                let property = effect.params[spec.id] ?? spec.makeProperty()
                params[spec.id] = read(property, base.appending(spec.id))
            }
            // An effect that draws along the layer's paths gets them here (`EffectContourInput`).
            if let input = descriptor.contourInput,
               let path = evaluation.contours(of: layer, in: composition, at: time, source: params[input.sourceParameterID]?.choice ?? 0,
                                              lineStart: params[input.lineStartParameterID]?.vec2 ?? .zero,
                                              lineEnd: params[input.lineEndParameterID]?.vec2 ?? .zero) {
                params[input.pathParameterID] = .path(path)
            }
            return PlannedEffect(instanceID: effect.id, typeID: effect.typeID, params: params)
        } : []

        return DraftSample(sample: LayerSample(content: content, bounds: bounds, masks: masks, effects: effects,
                                               transform: evaluation.matrix(layer, in: composition, at: time),
                                               anchor: read(layer.transform.anchorPoint, .anchorPoint).vec3 ?? .zero,
                                               opacity: opacity(read(layer.transform.opacity, .opacity)), layerTime: layerTime),
                           sourceKey: source.finalize())
    }

    private func footageContent(_ asset: MediaAsset, video: VideoStreamInfo, layer: Layer,
                                at time: MediaTime, key: inout ContentHasher) -> PlannedContent {
        key.combine(1)
        key.combine(evaluation.mediaKey(asset, video: video, intent: request.intent))
        let size = video.displaySize
        func frame(_ time: MediaTime) -> MediaFrameRequest {
            MediaFrameRequest(assetID: asset.id, time: time)
        }
        guard asset.kind != .image else {
            key.combine(MediaTime.zero)
            return .media(frame(.zero), size: size)
        }
        let interactive = request.intent == .interactive
        let blend = layer.switches.blendsFrames && !interactive
        let timing = FootageTiming(asset)
        let reverseStart = blend && layer.stretch < 0 && !layer.isTimeRemapEnabled
            ? timing.reverseBlendOrigin : max(.zero, timing.duration - MediaTime(ticks: 1))
        let mapped = evaluation.sourceTime(layer, in: composition, at: time, duration: reverseStart)
        let pair = blend ? timing.blend(at: mapped) : nil
        let first = pair?.first ?? timing.frame(at: mapped)
        key.combine(first)
        // FrameAccess.scrub may return a nearby decoded frame for this timestamp.
        key.combine(interactive)
        if let pair, pair.weight > 0 {
            key.combine(pair.second)
            key.combine(pair.weight)
            return .mediaBlend(first: frame(first), second: frame(pair.second), weight: pair.weight, size: size)
        }
        return .media(frame(first), size: size)
    }

    private func opacity(_ value: PropertyValue) -> Double {
        min(max((value.number ?? 100) / 100, 0), 1)
    }
}

private extension FramePlanner {
    func resolve(_ chosen: [Int], indices: [Int]) {
        var visiting = Array(repeating: false, count: composition.layers.count)
        for start in chosen where resolved[start] == nil {
            var stack: [(index: Int, next: Int)] = [(start, 0)]
            visiting[start] = true
            while let entry = stack.last {
                let i = entry.index
                if entry.next < dependencies[i].count {
                    stack[stack.count - 1].next += 1
                    let dependency = dependencies[i][entry.next]
                    if resolved[dependency] == nil && !visiting[dependency] {
                        visiting[dependency] = true
                        stack.append((dependency, 0))
                    }
                } else {
                    // Any still unresolved input is a back edge. Leave it disconnected so
                    // the renderer never recursively reads its own isolated picture.
                    resolved[i] = resolveLayer(i, indices: indices)
                    visiting[i] = false
                    stack.removeLast()
                }
            }
        }
    }

    func resolveLayer(_ i: Int, indices: [Int]) -> DraftLayer? {
        guard let samples = drafts[i] else { return nil }
        let model = composition.layers[i]
        func provider(_ id: UUID) -> (Int, DraftLayer)? {
            guard let layerIndex = position(id), indices[layerIndex] >= 0 else { return nil }
            guard let value = resolved[layerIndex] else {
                evaluation.diagnostic(.cycle, layer: model, "“\(model.name)” has a cycle through a matte or effect layer input.")
                return nil
            }
            return (indices[layerIndex], value)
        }
        let matteInput = model.matte.flatMap { provider($0.layerID) }
        let matte: PlannedMatte? = model.matte.flatMap { matte in
            matteInput.map { PlannedMatte(providerIndex: $0.0, channel: matte.channel, isInverted: matte.isInverted) }
        }

        var isolated: [ContentKey] = []
        var planned: [LayerSample] = []
        isolated.reserveCapacity(samples.count)
        planned.reserveCapacity(samples.count)
        for (slot, draft) in samples.enumerated() {
            var sample = draft.sample
            guard sample.isActive else {
                planned.append(sample)
                isolated.append(.empty)
                continue
            }

            var content = ContentHasher()
            content.combine(draft.sourceKey)
            content.combine(composition.blendDomain == .linear)
            content.combine(sample.masks.count)
            for mask in sample.masks {
                content.combine(mask.mode.rawValue)
                content.combine(mask.path)
                content.combine(mask.isInverted)
                content.combine(mask.feather.x)
                content.combine(mask.feather.y)
                content.combine(mask.opacity)
                content.combine(mask.expansion)
            }
            content.combine(sample.effects.count)
            for effectIndex in sample.effects.indices {
                let effect = sample.effects[effectIndex]
                content.combine(effect.typeID)
                if EffectCatalog.descriptor(for: effect.typeID)?.changesWithTime(effect.params) == true {
                    content.combine(sample.layerTime)
                    content.combine(composition.frameRate.numerator)
                    content.combine(composition.frameRate.denominator)
                }
                content.combine(effect.params.count)
                for name in effect.params.keys.sorted() {
                    guard let value = effect.params[name] else { continue }
                    content.combine(name)
                    if case .layer(let id) = value {
                        let input = id.flatMap(provider)
                        content.combine(input != nil)
                        if let input {
                            sample.effects[effectIndex].layerInputs[name] = input.0
                            hashInput(input.1, for: slot, consumerCount: samples.count, into: &content)
                        } else {
                            sample.effects[effectIndex].params[name] = .layer(nil)
                        }
                    } else {
                        content.combine(value)
                    }
                }
            }
            sample.contentKey = content.finalize()
            var placed = ContentHasher()
            placed.combine(sample.contentKey)
            placed.combine(sample.transform)
            if model.switches.is3D, let camera = samples.count > 1 ? (cameraSamples?[slot] ?? camera) : camera {
                placed.combine(camera.viewProjection)
            }
            placed.combine(sample.opacity)
            sample.placedKey = placed.finalize()
            var result = sample.placedKey
            if let matte, let matteInput {
                placed.combine(matte.channel.rawValue)
                placed.combine(matte.isInverted)
                hashInput(matteInput.1, for: slot, consumerCount: samples.count, into: &placed)
                result = placed.finalize()
            }
            isolated.append(result)
            planned.append(sample)
        }
        let layer = PlannedLayer(layerID: model.id, name: model.name, drawsInStack: draws[i],
                                 isAdjustment: model.switches.isAdjustment, blendMode: model.blendMode,
                                 preservesTransparency: model.switches.preservesTransparency, is3D: model.switches.is3D,
                                 matte: matte, samples: planned)
        return DraftLayer(layer: layer, isolatedKeys: isolated)
    }

    func hashInput(_ provider: DraftLayer, for slot: Int, consumerCount: Int, into hasher: inout ContentHasher) {
        if provider.isolatedKeys.count > 1, consumerCount == 1 {
            combineSamples(provider.isolatedKeys, into: &hasher)
        } else {
            hasher.combine(1)
            hasher.combine(provider.isolatedKeys[provider.isolatedKeys.count == 1 ? 0 : slot])
        }
    }
}

/// Repeating an identical isolated picture through the shutter leaves the pixels unchanged.
private func combineSamples(_ keys: [ContentKey], into hasher: inout ContentHasher) {
    if let first = keys.first, !keys.dropFirst().contains(where: { $0 != first }) {
        hasher.combine(1)
        hasher.combine(first)
    } else {
        hasher.combine(keys.count)
        for key in keys { hasher.combine(key) }
    }
}
