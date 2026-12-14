import Foundation

extension LayerTransform {
    static let properties: [(PropertyPath, WritableKeyPath<Self, AnimatedProperty> & Sendable)] = [
        (.anchorPoint, \.anchorPoint), (.position, \.position), (.scale, \.scale),
        (.rotation, \.rotation), (.opacity, \.opacity), (.orientation, \.orientation),
        (.xRotation, \.xRotation), (.yRotation, \.yRotation),
    ]
}

extension Layer {
    /// Visits stored properties, including inactive controls and parameters from newer versions.
    func visitStoredProperties(_ visit: (PropertyPath, AnimatedProperty) -> Void) {
        let transform = self.transform
        visit(.anchorPoint, transform.anchorPoint)
        visit(.position, transform.position)
        visit(.scale, transform.scale)
        visit(.rotation, transform.rotation)
        visit(.opacity, transform.opacity)
        visit(.orientation, transform.orientation)
        visit(.xRotation, transform.xRotation)
        visit(.yRotation, transform.yRotation)
        if let separated = transform.separatedPosition {
            visit(.xPosition, separated.x)
            visit(.yPosition, separated.y)
            visit(.zPosition, separated.z)
        }
        visit(.timeRemap, timeRemap)
        visit(.audioLevels, audioLevels)
        for mask in masks {
            let path = PropertyPath(["masks"]).appending(mask.id)
            visit(path.appending("path"), mask.path)
            visit(path.appending("feather"), mask.feather)
            visit(path.appending("opacity"), mask.opacity)
            visit(path.appending("expansion"), mask.expansion)
        }
        func visitGroup(_ values: [String: AnimatedProperty], under path: PropertyPath) {
            for (key, property) in values { visit(path.appending(key), property) }
        }
        for effect in effects { visitGroup(effect.params, under: PropertyPath(["effects"]).appending(effect.id)) }
        switch source {
        case .shape(let data):
            func visitItems(_ items: [ShapeItem], under path: PropertyPath) {
                for item in items {
                    let itemPath = path.appending(item.id)
                    visitGroup(item.properties, under: itemPath)
                    visitItems(item.items, under: itemPath)
                }
            }
            visitItems(data.contents, under: PropertyPath(["contents"]))
        case .text(let data):
            visit(.sourceText, data.sourceText)
            if let options = data.pathOptions { visitGroup(options.properties, under: PropertyPath(["text", "pathOptions"])) }
            if let outline = data.outline { visitGroup(outline.properties, under: PropertyPath(["text", "outline"])) }
            for animator in data.animators {
                let path = PropertyPath(["text", "animators"]).appending(animator.id)
                visitGroup(animator.properties, under: path)
                for selector in animator.selectors {
                    visitGroup(selector.properties, under: path.appending("selectors").appending(selector.id))
                }
            }
        case .camera(let data):
            visitGroup(data.properties, under: PropertyPath(["camera"]))
        default: break
        }
    }

    /// Applies a value edit to every stored property, including controls hidden by a layer switch.
    mutating func mapStoredProperties(_ edit: (inout AnimatedProperty) -> Void) {
        editPropertyStorage { storage in
            for (_, key) in LayerTransform.properties { edit(&storage.transform[keyPath: key]) }
            if storage.transform.separatedPosition != nil {
                for d in 0..<3 { edit(&storage.transform.separatedPosition![d]) }
            }
            edit(&storage.timeRemap)
            edit(&storage.audioLevels)
            for index in storage.masks.indices { storage.masks[index].mapProperties(edit) }
            for index in storage.effects.indices { storage.effects[index].params.editValues(edit) }
            switch storage.source {
            case .shape(var data):
                for i in data.contents.indices { data.contents[i].mapProperties(edit) }
                storage.source = .shape(data)
            case .text(var data):
                edit(&data.sourceText)
                data.pathOptions?.properties.editValues(edit)
                data.outline?.properties.editValues(edit)
                for i in data.animators.indices { data.animators[i].mapProperties(edit) }
                storage.source = .text(data)
            case .camera(var data):
                data.properties.editValues(edit)
                storage.source = .camera(data)
            default: break
            }
        }
    }

    mutating func refreshElementIDs() {
        mapStoredProperties { $0.refreshKeyIDs() }
        for i in markers.indices { markers[i].id = UUID() }
        var newMaskIDs: [UUID: UUID] = [:]
        for i in masks.indices {
            let id = UUID()
            newMaskIDs[masks[i].id] = id
            masks[i].id = id
        }
        for i in effects.indices { effects[i].id = UUID() }
        switch source {
        case .shape(var data):
            for i in data.contents.indices { data.contents[i].refreshIDs() }
            source = .shape(data)
        case .text(var data):
            for i in data.animators.indices {
                data.animators[i].id = UUID()
                for j in data.animators[i].selectors.indices { data.animators[i].selectors[j].id = UUID() }
            }
            if let old = data.pathOptions?.maskID, let new = newMaskIDs[old] { data.pathOptions?.maskID = new }
            source = .text(data)
        default: break
        }
    }

    mutating func remapLayerInputs(_ map: (UUID) -> UUID?) {
        // Effects are the layer-input controls in the document model. Avoid copying untouched boxes
        // when deleting layers or applying a preset.
        guard effects.contains(where: { $0.params.values.contains { $0.kind == .layer } }) else { return }
        mapStoredProperties { property in
            if case .layer(let id) = property.base, let id { property.base = .layer(map(id)) }
            if property.kind == .layer {
                property.keyframes = property.keyframes.map { key in
                    var key = key
                    if case .layer(let id) = key.value, let id { key.value = .layer(map(id)) }
                    return key
                }
            }
        }
    }
}

extension Dictionary where Value == AnimatedProperty {
    mutating func editValues(_ edit: (inout AnimatedProperty) -> Void) {
        for index in indices { edit(&values[index]) }
    }
}

extension AnimatedProperty {
    mutating func refreshKeyIDs() {
        keyframes = keyframes.map { key in
            var copy = key
            copy.id = UUID()
            return copy
        }
    }
}

extension Mask {
    mutating func mapProperties(_ edit: (inout AnimatedProperty) -> Void) {
        edit(&path); edit(&feather); edit(&opacity); edit(&expansion)
    }
}

extension ShapeItem {
    mutating func mapProperties(_ edit: (inout AnimatedProperty) -> Void) {
        properties.editValues(edit)
        for i in items.indices { items[i].mapProperties(edit) }
    }

    mutating func refreshIDs() {
        id = UUID()
        for i in items.indices { items[i].refreshIDs() }
    }
}

extension TextAnimator {
    mutating func mapProperties(_ edit: (inout AnimatedProperty) -> Void) {
        properties.editValues(edit)
        for i in selectors.indices { selectors[i].properties.editValues(edit) }
    }
}

extension Layer {
    var hasUnboundedExpressions: Bool {
        let transform = self.transform
        if timeRemap.hasUnboundedExpression || audioLevels.hasUnboundedExpression
            || transform.anchorPoint.hasUnboundedExpression || transform.position.hasUnboundedExpression || transform.scale.hasUnboundedExpression
            || transform.rotation.hasUnboundedExpression || transform.opacity.hasUnboundedExpression || transform.orientation.hasUnboundedExpression
            || transform.xRotation.hasUnboundedExpression || transform.yRotation.hasUnboundedExpression { return true }
        if let separated = transform.separatedPosition, (0..<3).contains(where: { separated[$0].hasUnboundedExpression }) { return true }
        if masks.isEmpty && effects.isEmpty {
            switch source {
            case .null, .solid, .footage, .precomp: return false
            default: break
            }
        }
        var found = false
        visitStoredProperties { _, property in found = found || property.hasUnboundedExpression }
        return found
    }
}

private extension AnimatedProperty {
    var hasUnboundedExpression: Bool {
        guard let expression, expression.isEnabled else { return false }
        // A plain arithmetic expression using only the sampled value and current time is local.
        // Without the evaluator, treat any additional identifiers or syntax as potentially unbounded.
        let allowed = "0123456789 .+-*/%()<>!=&|?:\t\r\n"
        var identifier = ""
        for character in expression.text {
            if character.isLetter || (!identifier.isEmpty && (character.isNumber || character == "_")) {
                identifier.append(character)
                continue
            }
            if !identifier.isEmpty && identifier != "time" && identifier != "value" { return true }
            identifier = ""
            if !allowed.contains(character) { return true }
        }
        return !identifier.isEmpty && identifier != "time" && identifier != "value"
    }
}
