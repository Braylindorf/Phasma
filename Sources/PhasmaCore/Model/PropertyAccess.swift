// OWNER: lead (contract). The signatures and the path grammar (see `PropertyPath`) are fixed. The Core
// workstream owns the bodies.
import Foundation

extension Layer {
    /// The property at `path`, or nil when the layer has no such property.
    ///
    /// Shape items, effect parameters, selectors and animators that don't store a property yet return
    /// a fresh one at its spec's default, so every row of `propertyTree` can be read.
    public func property(at path: PropertyPath) -> AnimatedProperty? {
        let c = path.components
        guard let group = c.first else { return nil }
        switch group {
        case "transform":
            guard c.count == 2 else { return nil }
            switch c[1] {
            case "anchorPoint": return transform.anchorPoint
            case "position": return transform.separatedPosition == nil ? transform.position : nil
            case "xPosition": return transform.separatedPosition?.x
            case "yPosition": return transform.separatedPosition?.y
            case "zPosition": return hasZPosition ? transform.separatedPosition?.z : nil
            case "scale": return transform.scale
            case "rotation": return transform.rotation
            case "opacity": return transform.opacity
            case "orientation": return switches.is3D ? transform.orientation : nil
            case "xRotation": return switches.is3D ? transform.xRotation : nil
            case "yRotation": return switches.is3D ? transform.yRotation : nil
            default: return nil
            }
        case "timeRemap":
            return c.count == 1 ? timeRemap : nil
        case "audio":
            return c.count == 2 && c[1] == "levels" ? audioLevels : nil
        case "masks":
            guard c.count == 3, let mask = masks.first(where: { $0.id.uuidString == c[1] }) else { return nil }
            switch c[2] {
            case "path": return mask.path
            case "feather": return mask.feather
            case "opacity": return mask.opacity
            case "expansion": return mask.expansion
            default: return nil
            }
        case "effects":
            guard c.count == 3, let effect = effects.first(where: { $0.id.uuidString == c[1] }) else { return nil }
            return effect.params[c[2]] ?? EffectCatalog.descriptor(for: effect.typeID)?.parameter(c[2])?.makeProperty()
        case "contents":
            guard case .shape(let data) = source, c.count >= 3,
                  let item = Self.shapeItem(in: data.contents, ids: c[1..<(c.count - 1)]) else { return nil }
            return item.property(c[c.count - 1])
        case "text":
            guard case .text(let data) = source else { return nil }
            if c.count == 2, c[1] == "sourceText" { return data.sourceText }
            if c.count == 3, c[1] == "pathOptions" { return data.pathOptions?.property(c[2]) }
            if c.count == 3, c[1] == "outline" { return data.outline?.property(c[2]) }
            guard c.count >= 4, c[1] == "animators", let animator = data.animators.first(where: { $0.id.uuidString == c[2] }) else { return nil }
            if c.count == 4 { return animator.properties[c[3]] ?? TextAnimator.specs.first { $0.id == c[3] }?.makeProperty() }
            guard c.count == 6, c[3] == "selectors", let selector = animator.selectors.first(where: { $0.id.uuidString == c[4] }) else { return nil }
            return selector.property(c[5])
        case "camera":
            guard case .camera(let data) = source, c.count == 2 else { return nil }
            return data.properties[c[1]] ?? CameraData.specs.first { $0.id == c[1] }?.makeProperty()
        default:
            return nil
        }
    }

    /// Changes the property at `path` in place. Returns false (and changes nothing) when there is no
    /// such property.
    @discardableResult
    public mutating func updateProperty(at path: PropertyPath, _ body: (inout AnimatedProperty) -> Void) -> Bool {
        guard var property = property(at: path) else { return false }
        body(&property)
        return setProperty(property, at: path)
    }

    /// Replaces the property at `path`. Returns false when there is no such property.
    @discardableResult
    public mutating func setProperty(_ property: AnimatedProperty, at path: PropertyPath) -> Bool {
        let c = path.components
        guard let group = c.first, self.property(at: path) != nil else { return false }
        switch group {
        case "transform":
            switch c[1] {
            case "anchorPoint": transform.anchorPoint = property
            case "position": transform.position = property
            case "xPosition": transform.separatedPosition?.x = property
            case "yPosition": transform.separatedPosition?.y = property
            case "zPosition": transform.separatedPosition?.z = property
            case "scale": transform.scale = property
            case "rotation": transform.rotation = property
            case "opacity": transform.opacity = property
            case "orientation": transform.orientation = property
            case "xRotation": transform.xRotation = property
            case "yRotation": transform.yRotation = property
            default: return false
            }
        case "timeRemap":
            timeRemap = property
        case "audio":
            audioLevels = property
        case "masks":
            guard let index = masks.firstIndex(where: { $0.id.uuidString == c[1] }) else { return false }
            switch c[2] {
            case "path": masks[index].path = property
            case "feather": masks[index].feather = property
            case "opacity": masks[index].opacity = property
            case "expansion": masks[index].expansion = property
            default: return false
            }
        case "effects":
            guard let index = effects.firstIndex(where: { $0.id.uuidString == c[1] }) else { return false }
            effects[index].params[c[2]] = property
        case "contents":
            guard case .shape(var data) = source else { return false }
            guard Self.updateShapeItem(in: &data.contents, ids: c[1..<(c.count - 1)], { $0.properties[c[c.count - 1]] = property }) else { return false }
            source = .shape(data)
        case "text":
            guard case .text(var data) = source else { return false }
            if c.count == 2 {
                data.sourceText = property
            } else if c.count == 3, c[1] == "outline" {
                guard data.outline != nil, TextOutlineAppearance.specs.contains(where: { $0.id == c[2] }) else { return false }
                data.outline?.properties[c[2]] = property
            } else if c.count == 3 {
                guard c[1] == "pathOptions", data.pathOptions != nil, TextPathOptions.specs.contains(where: { $0.id == c[2] }) else { return false }
                data.pathOptions?.properties[c[2]] = property
            } else {
                guard let a = data.animators.firstIndex(where: { $0.id.uuidString == c[2] }) else { return false }
                if c.count == 4 {
                    data.animators[a].properties[c[3]] = property
                } else {
                    guard let s = data.animators[a].selectors.firstIndex(where: { $0.id.uuidString == c[4] }) else { return false }
                    data.animators[a].selectors[s].properties[c[5]] = property
                }
            }
            source = .text(data)
        case "camera":
            guard case .camera(var data) = source else { return false }
            data.properties[c[1]] = property
            source = .camera(data)
        default:
            return false
        }
        return true
    }

    /// What kind of property `path` names: its spec, or nil when there is no such property.
    public func spec(at path: PropertyPath) -> PropertySpec? {
        Self.find(path, in: propertyTree())?.spec
    }

    /// The layer's property outline, top-level groups in the order the timeline shows them:
    /// Text or Contents, Masks, Effects, Transform, Camera Options, Audio, Time Remap (only the ones
    /// this layer has). Every `.property` node can be read with `property(at:)`.
    public func propertyTree() -> [PropertyNode] {
        var groups: [PropertyNode] = []
        func leaves(_ specs: [PropertySpec], under base: PropertyPath) -> [PropertyNode] {
            specs.map { PropertyNode(path: base.appending($0.id), name: $0.name, content: .property($0)) }
        }

        switch source {
        case .text(let data):
            let base = PropertyPath(["text"])
            var children = [PropertyNode(path: .sourceText, name: "Source Text",
                                         content: .property(PropertySpec(id: "sourceText", name: "Source Text", kind: .text,
                                                                         defaultValue: .text(TextDocument()))))]
            if data.pathOptions != nil {
                let optionsPath = base.appending("pathOptions")
                children.append(PropertyNode(path: optionsPath, name: "Path Options", children: leaves(TextPathOptions.specs, under: optionsPath)))
            }
            if data.outline != nil {
                let outlinePath = base.appending("outline")
                children.append(PropertyNode(path: outlinePath, name: "Outline", children: leaves(TextOutlineAppearance.specs, under: outlinePath)))
            }
            for animator in data.animators {
                let animatorPath = base.appending("animators").appending(animator.id)
                var rows: [PropertyNode] = animator.selectors.map { selector in
                    let selectorPath = animatorPath.appending("selectors").appending(selector.id)
                    return PropertyNode(path: selectorPath, name: selector.name, children: leaves(selector.specs, under: selectorPath))
                }
                rows += leaves(TextAnimator.specs.filter { animator.properties[$0.id] != nil }, under: animatorPath)
                children.append(PropertyNode(path: animatorPath, name: animator.name, children: rows, isEnabled: animator.isEnabled))
            }
            groups.append(PropertyNode(path: base, name: "Text", children: children))
        case .shape(let data):
            let base = PropertyPath(["contents"])
            groups.append(PropertyNode(path: base, name: "Contents", children: data.contents.map { Self.shapeNode($0, under: base) }))
        default:
            break
        }

        if !masks.isEmpty {
            let base = PropertyPath(["masks"])
            groups.append(PropertyNode(path: base, name: "Masks", children: masks.map { mask in
                let maskPath = base.appending(mask.id)
                return PropertyNode(path: maskPath, name: mask.name, children: leaves(Mask.specs, under: maskPath), isEnabled: mask.mode != .none)
            }))
        }

        if !effects.isEmpty {
            let base = PropertyPath(["effects"])
            groups.append(PropertyNode(path: base, name: "Effects", children: effects.map { effect in
                let effectPath = base.appending(effect.id)
                let descriptor = EffectCatalog.descriptor(for: effect.typeID)
                return PropertyNode(path: effectPath, name: effect.name.isEmpty ? (descriptor?.name ?? effect.typeID) : effect.name,
                                    children: leaves(descriptor?.parameters ?? [], under: effectPath), isEnabled: effect.isEnabled)
            }))
        }

        if case .camera = source {
            groups.append(PropertyNode(path: PropertyPath(["transform"]), name: "Transform",
                                       children: leaves(LayerTransform.specs(is3D: true, separated: transform.separatedPosition != nil).filter { $0.id != "opacity" && $0.id != "scale" && $0.id != "anchorPoint" },
                                                        under: PropertyPath(["transform"]))))
            groups.append(PropertyNode(path: PropertyPath(["camera"]), name: "Camera Options",
                                       children: leaves(CameraData.specs, under: PropertyPath(["camera"]))))
        } else {
            groups.append(PropertyNode(path: PropertyPath(["transform"]), name: "Transform",
                                       children: leaves(LayerTransform.specs(is3D: switches.is3D, separated: transform.separatedPosition != nil),
                                                        under: PropertyPath(["transform"]))))
        }

        if hasAudioProperties {
            groups.append(PropertyNode(path: PropertyPath(["audio"]), name: "Audio", children: [
                PropertyNode(path: .audioLevels, name: "Audio Levels",
                             content: .property(.vec2("levels", "Audio Levels", default: .zero, unit: .decibels))),
            ]))
        }
        if isTimeRemapEnabled {
            groups.append(PropertyNode(path: .timeRemap, name: "Time Remap",
                                       content: .property(.number("timeRemap", "Time Remap", default: 0, unit: .seconds))))
        }
        return groups
    }

    /// True for sources that can carry sound (footage and nested compositions).
    public var hasAudioProperties: Bool {
        switch source {
        case .footage, .precomp: true
        default: false
        }
    }

    /// Every property of the layer that has keyframes or an expression, with its path.
    public func animatedProperties() -> [(path: PropertyPath, property: AnimatedProperty)] {
        var result: [(PropertyPath, AnimatedProperty)] = []
        visitStoredProperties { path, property in
            if property.isAnimated || property.expression != nil { result.append((path, property)) }
        }
        return result.sorted { $0.0.description < $1.0.description }
    }

    // MARK: Internals

    private static func find(_ path: PropertyPath, in nodes: [PropertyNode]) -> PropertyNode? {
        for node in nodes {
            if node.path == path { return node }
            if path.hasPrefix(node.path), let found = find(path, in: node.children) { return found }
        }
        return nil
    }

    private static func shapeNode(_ item: ShapeItem, under base: PropertyPath) -> PropertyNode {
        let path = base.appending(item.id)
        var children = item.items.map { shapeNode($0, under: path) }
        children += item.type.specs.map { PropertyNode(path: path.appending($0.id), name: $0.name, content: .property($0)) }
        return PropertyNode(path: path, name: item.name, children: children, isEnabled: item.isEnabled)
    }

    static func shapeItem(in items: [ShapeItem], ids: ArraySlice<String>) -> ShapeItem? {
        guard let first = ids.first, let item = items.first(where: { $0.id.uuidString == first }) else { return nil }
        return ids.count == 1 ? item : shapeItem(in: item.items, ids: ids.dropFirst())
    }

    static func updateShapeItem(in items: inout [ShapeItem], ids: ArraySlice<String>, _ body: (inout ShapeItem) -> Void) -> Bool {
        guard let first = ids.first, let index = items.firstIndex(where: { $0.id.uuidString == first }) else { return false }
        if ids.count == 1 {
            body(&items[index])
            return true
        }
        return updateShapeItem(in: &items[index].items, ids: ids.dropFirst(), body)
    }
}

extension LayerTransform {
    /// The matrix that carries the layer's own pixel space into its parent's space at layer time
    /// `time`, from the keyframed values (see the type's documentation for the formula). PhasmaEval
    /// uses `matrix(anchor:position:scale:…)` with expression results instead.
    public func matrix(at time: MediaTime, is3D: Bool) -> Matrix4 {
        Self.matrix(anchorPoint: anchorPoint.value(at: time).vec3 ?? .zero, position: positionValue(at: time).vec3 ?? .zero,
                    scale: scale.value(at: time).vec3 ?? Vec3(100, 100, 100), rotation: rotation.value(at: time).number ?? 0,
                    orientation: orientation.value(at: time).vec3 ?? .zero, xRotation: xRotation.value(at: time).number ?? 0,
                    yRotation: yRotation.value(at: time).number ?? 0, is3D: is3D)
    }

    /// The same matrix from already-sampled values. A 2D scale's missing z is 100%.
    public static func matrix(anchorPoint: Vec3, position: Vec3, scale: Vec3, rotation: Double, orientation: Vec3 = .zero,
                              xRotation: Double = 0, yRotation: Double = 0, is3D: Bool) -> Matrix4 {
        let s = Matrix4.scale(Vec3(scale.x / 100, scale.y / 100, is3D ? scale.z / 100 : 1))
        var r = Matrix4.rotationZ(degrees: rotation)
        if is3D {
            r = .rotationX(degrees: orientation.x) * .rotationY(degrees: orientation.y) * .rotationZ(degrees: orientation.z)
                * .rotationX(degrees: xRotation) * .rotationY(degrees: yRotation) * r
        }
        let anchor = is3D ? anchorPoint : Vec3(anchorPoint.x, anchorPoint.y, 0)
        let place = is3D ? position : Vec3(position.x, position.y, 0)
        return .translation(place) * r * s * .translation(-anchor)
    }
}
