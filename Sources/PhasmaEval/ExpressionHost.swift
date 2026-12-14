import Foundation
import PhasmaCore
import PhasmaExpressions

extension Evaluation: ExpressionHostMetadata, ExpressionCheckboxHost {
    package func isCheckboxControl(_ address: PropertyAddress) -> Bool {
        let components = address.path.components
        guard components.count == 3, components[0] == "effects", components[2] == "checkbox",
              let comp = index.compositions[address.compositionID],
              let layer = index.layer(address.layerID, in: comp) else { return false }
        return layer.effects.contains { $0.typeID == ExpressionControls.checkbox.id && $0.id.uuidString == components[1] }
    }

    func composition(_ id: UUID) -> ExpressionComposition? {
        index.compositions[id].map {
            ExpressionComposition(compositionID: id, name: $0.name, width: Double($0.size.width),
                                  height: Double($0.size.height), duration: $0.duration.seconds,
                                  frameDuration: $0.frameRate.frameDuration.seconds, layerCount: $0.layers.count)
        }
    }

    func composition(named name: String) -> ExpressionComposition? {
        let name = normalized(name)
        return evaluator.project.compositions.first { normalized($0.name) == name }.flatMap { composition($0.id) }
    }

    func layer(in compositionID: UUID, index oneBased: Int) -> ExpressionLayer? {
        guard let comp = index.compositions[compositionID], oneBased > 0, oneBased <= comp.layers.count else { return nil }
        return expressionLayer(comp.layers[oneBased - 1], in: comp, index: oneBased)
    }

    func layer(in compositionID: UUID, named name: String) -> ExpressionLayer? {
        guard let comp = index.compositions[compositionID] else { return nil }
        let name = normalized(name)
        guard let i = comp.layers.firstIndex(where: { normalized($0.name) == name }) else { return nil }
        return expressionLayer(comp.layers[i], in: comp, index: i + 1)
    }

    func parent(of layer: ExpressionLayer) -> ExpressionLayer? {
        guard let comp = index.compositions[layer.compositionID], let model = index.layer(layer.layerID, in: comp),
              let id = model.parentID, let i = index.position(id, in: comp) else { return nil }
        return expressionLayer(comp.layers[i], in: comp, index: i + 1)
    }

    private func expressionLayer(_ layer: Layer, in comp: Composition, index: Int) -> ExpressionLayer {
        let size = evaluator.project.sourceSize(of: layer, in: comp)
        return ExpressionLayer(compositionID: comp.id, layerID: layer.id, name: layer.name, index: index,
                               inPoint: layer.inPoint.seconds, outPoint: layer.outPoint.seconds, startTime: layer.startTime.seconds,
                               width: Double(size.width), height: Double(size.height), hasParent: layer.parentID != nil)
    }

    func property(of layer: ExpressionLayer, steps: [String]) -> PropertyAddress? {
        guard let comp = index.compositions[layer.compositionID], let model = index.layer(layer.layerID, in: comp) else { return nil }
        if let (node, _) = propertyNode(of: layer, steps: steps), node.spec != nil,
           model.property(at: node.path) != nil {
            return PropertyAddress(compositionID: comp.id, layerID: model.id, path: node.path)
        }
        if model.isPositionSeparated, isSeparatedPositionLookup(steps) {
            return PropertyAddress(compositionID: comp.id, layerID: model.id, path: .position)
        }
        return nil
    }

    private func propertyNode(of layer: ExpressionLayer, steps: [String]) -> (PropertyNode, Int)? {
        guard let comp = index.compositions[layer.compositionID], let model = index.layer(layer.layerID, in: comp),
              !steps.isEmpty else { return nil }
        let root: [PropertyNode]
        if let cached = outlines[comp.id]?[model.id] {
            root = cached
        } else {
            root = model.propertyTree()
            outlines[comp.id, default: [:]][model.id] = root
        }

        var current: PropertyNode?
        var candidates = root
        var childrenOnly = false
        var pendingFilter = false
        var ordinal = 1
        for step in steps {
            let name = normalized(step)
            switch name {
            case "content" where current?.path.first == "contents",
                 "contents" where current?.path.first == "contents":
                childrenOnly = true
                continue
            case "animator" where current?.path.first == "text",
                 "animators" where current?.path.first == "text",
                 "selector" where current?.path.first == "text",
                 "selectors" where current?.path.first == "text":
                let segment = name.hasPrefix("animator") ? "animators" : "selectors"
                candidates = candidates.filter { $0.path.parent.last == segment }
                pendingFilter = true
                continue
            case "property" where current?.path.first == "text",
                 "properties" where current?.path.first == "text":
                candidates = candidates.filter { $0.spec != nil }
                pendingFilter = true
                continue
            default: break
            }

            let scope = childrenOnly ? candidates.filter { $0.spec == nil } : candidates
            childrenOnly = false
            pendingFilter = false
            let group = current?.path.last
            let parentGroup = current?.path.parent.last
            let node: PropertyNode?
            if let i = Int(name), i > 0, i <= scope.count {
                node = scope[i - 1]
            } else {
                let alias = switch (name, group, parentGroup) {
                case ("effect", nil, _), ("fx", nil, _): "effects"
                case ("mask", nil, _): "masks"
                case ("content", nil, _): "contents"
                case ("zrotation", "transform", _): "rotation"
                case ("maskpath", _, _): "path"
                case ("audiolevels", "audio", _): "levels"
                case ("wigglessecond", _, "selectors"), ("wigglespersec", _, "selectors"): "wigglespersecond"
                case ("loopevery", _, "selectors"), ("loopeverywiggles", _, "selectors"): "loopknots"
                case ("damping", _, "selectors"): "dampingratio"
                case ("bounces", _, "selectors"): "cycles"
                default: name
                }
                node = scope.first {
                    normalized($0.name) == name || normalized($0.path.last ?? "") == alias || normalized($0.path.last ?? "") == name
                } ?? effectAlias(name, parent: current?.path, children: scope, layer: model) ?? (current == nil ? root.lazy.compactMap { top in
                    top.children.first { child in
                        child.spec != nil && (normalized(child.name) == name || normalized(child.path.last ?? "") == alias)
                    }
                }.first : nil)
            }
            guard let node else { return nil }
            if let i = scope.firstIndex(where: { $0.path == node.path }) {
                ordinal = i + 1
            } else if let siblings = root.first(where: { $0.children.contains(where: { $0.path == node.path }) })?.children,
                      let i = siblings.firstIndex(where: { $0.path == node.path }) {
                ordinal = i + 1
            }
            current = node
            candidates = node.children
        }

        guard !childrenOnly, !pendingFilter, let node = current else { return nil }
        return (node, ordinal)
    }

    private func separatedPositionLayer(for address: PropertyAddress) -> (Layer, SeparatedPosition)? {
        guard address.path == .position,
              let comp = index.compositions[address.compositionID],
              let layer = index.layer(address.layerID, in: comp),
              let separated = layer.transform.separatedPosition else { return nil }
        return (layer, separated)
    }

    func value(of address: PropertyAddress, at time: Double, preExpression: Bool) throws -> PropertyValue? {
        guard time.isFinite else { throw ExpressionError("The property was sampled at a time that isn't finite.") }
        let at = MediaTime(seconds: time)
        if let (layer, separated) = separatedPositionLayer(for: address) {
            func readDimension(_ property: AnimatedProperty, _ path: PropertyPath) throws(ExpressionError) -> Double {
                let dimAddress = PropertyAddress(compositionID: address.compositionID, layerID: layer.id, path: path)
                if preExpression || isActiveEvaluation(dimAddress, at: at) {
                    return property.value(at: layer.layerTime(at: at)).number ?? 0
                }
                return try evaluate(property, address: dimAddress, layer: layer, at: at).number ?? 0
            }
            let x = try readDimension(separated.x, .xPosition)
            let y = try readDimension(separated.y, .yPosition)
            if layer.switches.is3D || layer.source.camera != nil {
                let z = try readDimension(separated.z, .zPosition)
                return .vec3(Vec3(x, y, z))
            }
            return .vec2(Vec2(x, y))
        }
        guard let (layer, property) = property(address) else { return nil }
        if preExpression { return property.value(at: layer.layerTime(at: at)) }
        return try evaluate(property, address: address, layer: layer, at: at)
    }

    func velocity(of address: PropertyAddress, at time: Double) throws -> [Double] {
        guard time.isFinite else { throw ExpressionError("Velocity was sampled at a time that isn't finite.") }
        let at = MediaTime(seconds: time)
        if let (layer, separated) = separatedPositionLayer(for: address) {
            func readVelocity(_ property: AnimatedProperty, _ path: PropertyPath) throws(ExpressionError) -> Double {
                let dimAddress = PropertyAddress(compositionID: address.compositionID, layerID: layer.id, path: path)
                if isActiveProperty(dimAddress) {
                    return property.velocity(at: layer.layerTime(at: at)).first ?? 0
                }
                return try derivative(property, address: dimAddress, layer: layer, at: at).first ?? 0
            }
            let vx = try readVelocity(separated.x, .xPosition)
            let vy = try readVelocity(separated.y, .yPosition)
            if layer.switches.is3D || layer.source.camera != nil {
                return [vx, vy, try readVelocity(separated.z, .zPosition)]
            }
            return [vx, vy]
        }
        guard let (layer, property) = property(address) else { return [] }
        if isActiveProperty(address) {
            return property.velocity(at: layer.layerTime(at: at))
        }
        return try derivative(property, address: address, layer: layer, at: at)
    }

    func derivative(_ property: AnimatedProperty, address: PropertyAddress, layer: Layer,
                    at time: MediaTime) throws(ExpressionError) -> [Double] {
        guard property.expression?.isEnabled == true else { return property.velocity(at: layer.layerTime(at: time)) }
        let step = MediaTime(ticks: MediaTime.ticksPerSecond / 10_000)
        let a = try evaluate(property, address: address, layer: layer, at: time - step).components ?? []
        let b = try evaluate(property, address: address, layer: layer, at: time + step).components ?? []
        return zip(a, b).map { ($1 - $0) / (2 * step.seconds) }
    }

    func keys(of address: PropertyAddress) -> [ExpressionKey] {
        guard let (layer, property) = property(address) else { return [] }
        let checkbox = isCheckboxControl(address)
        return property.keyframes.enumerated().map {
            let value = checkbox ? PropertyValue.number($1.value.bool == true ? 1 : 0) : $1.value
            return ExpressionKey(index: $0 + 1, time: ($1.time + layer.startTime).seconds, value: value)
        }
    }

    func layerToComposition(_ layer: ExpressionLayer, at time: Double) throws -> Matrix4 {
        guard time.isFinite else { throw ExpressionError("The transform was sampled at a time that isn't finite.") }
        guard let comp = index.compositions[layer.compositionID], let model = index.layer(layer.layerID, in: comp) else { return .identity }
        let errors = errorCount, at = MediaTime(seconds: time)
        var result = matrix(model, in: comp, at: at)
        if model.switches.is3D || model.source.camera != nil {
            result = plannedCamera(in: comp, at: at).viewProjection * result
        }
        if errorCount != errors, let lastError { throw lastError }
        return result
    }

    func expressionBackground(in compositionID: UUID) -> RGBAColor? {
        index.compositions[compositionID]?.backgroundColor
    }

    var expressionColorDepth: Int? { 32 }

    func expressionTimeDisplay(in compositionID: UUID) -> ExpressionTimeDisplay? {
        index.compositions[compositionID].map {
            var settings = ExpressionTimeDisplay(dropFrame: $0.frameRate.usesDropFrameTimecode)
            settings.frameRate = $0.frameRate
            return settings
        }
    }

    func expressionPropertyMetadata(in layer: ExpressionLayer, steps: [String]) -> ExpressionPropertyMetadata? {
        if let (node, ordinal) = propertyNode(of: layer, steps: steps) {
            return ExpressionPropertyMetadata(name: node.name, index: ordinal)
        }
        if let comp = index.compositions[layer.compositionID], let model = index.layer(layer.layerID, in: comp),
           model.isPositionSeparated, isSeparatedPositionLookup(steps) {
            return ExpressionPropertyMetadata(name: "Position", index: model.source.camera != nil ? 1 : 2)
        }
        return nil
    }

    func expressionLayerToWorld(_ layer: ExpressionLayer, at time: Double) throws -> Matrix4? {
        guard time.isFinite else { throw ExpressionError("The transform was sampled at a time that isn't finite.") }
        guard let comp = index.compositions[layer.compositionID], let model = index.layer(layer.layerID, in: comp),
              model.switches.is3D || model.source.camera != nil else { return nil }
        let errors = errorCount
        let world = matrix(model, in: comp, at: MediaTime(seconds: time))
        if errorCount != errors, let lastError { throw lastError }
        return world
    }

    func expressionActiveCamera(in compositionID: UUID, at time: Double) -> ExpressionLayer? {
        guard time.isFinite, let comp = index.compositions[compositionID],
              let camera = activeCamera(in: comp, at: MediaTime(seconds: time)),
              let i = index.position(camera.id, in: comp) else { return nil }
        return expressionLayer(camera, in: comp, index: i + 1)
    }

    func sourceRect(of layer: ExpressionLayer, at time: Double) throws -> Rect {
        try expressionSourceRect(of: layer, at: time, includeExtents: false)
    }

    func expressionSourceRect(of layer: ExpressionLayer, at time: Double, includeExtents: Bool) throws -> Rect {
        guard time.isFinite else { throw ExpressionError("The content bounds were sampled at a time that isn't finite.") }
        guard let comp = index.compositions[layer.compositionID], let model = index.layer(layer.layerID, in: comp) else { return .zero }
        let errors = errorCount
        let result = sourceRect(of: model, in: comp, at: MediaTime(seconds: time), includeExtents: includeExtents)
        if errorCount != errors, let lastError { throw lastError }
        return result
    }

    func markers(of layer: ExpressionLayer?, in compositionID: UUID) -> [ExpressionKey] {
        guard let comp = index.compositions[compositionID] else { return [] }
        let markers: [Marker]
        let start: MediaTime
        if let layer {
            guard layer.compositionID == compositionID, let model = index.layer(layer.layerID, in: comp) else { return [] }
            markers = model.markers
            start = model.startTime
        } else {
            markers = comp.markers
            start = .zero
        }
        return markers.sorted { $0.time < $1.time }.enumerated().map {
            ExpressionKey(index: $0 + 1, time: ($1.time + start).seconds, value: .text(TextDocument(text: $1.comment)))
        }
    }
}

private func normalized(_ value: String) -> String {
    String(value.lowercased().filter { !$0.isWhitespace })
}

private func isSeparatedPositionLookup(_ steps: [String]) -> Bool {
    let names = steps.map(normalized)
    return names == ["transform", "position"] || names == ["position"]
}

private func effectAlias(_ name: String, parent: PropertyPath?, children: [PropertyNode], layer: Layer) -> PropertyNode? {
    guard let path = parent, path.first == "effects" else { return nil }
    if path.components.count == 1 {
        guard let effect = layer.effects.first(where: {
            normalized($0.typeID) == name || controlMatchName(for: $0.typeID) == name
        }) else { return nil }
        return children.first { $0.path.last == effect.id.uuidString }
    }
    // The five fixed Expression Controls each expose a single parameter.
    guard path.components.count == 2, let effect = layer.effects.first(where: { $0.id.uuidString == path.last }),
          let match = controlMatchName(for: effect.typeID), name == match + "-0001" else { return nil }
    return children.first
}

private func controlMatchName(for typeID: String) -> String? {
    switch typeID {
    case ExpressionControls.slider.id: "adbeslidercontrol"
    case ExpressionControls.angle.id: "adbeanglecontrol"
    case ExpressionControls.checkbox.id: "adbecheckboxcontrol"
    case ExpressionControls.point.id: "adbepointcontrol"
    case ExpressionControls.color.id: "adbecolorcontrol"
    default: nil
    }
}
