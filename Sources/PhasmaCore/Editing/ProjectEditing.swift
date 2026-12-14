import Foundation

extension Project {
    /// Nests selected layers at the highest selected stack position. Moving attributes keeps selected
    /// layers and their internal links intact. A single layer can leave its appearance controls outside.
    @discardableResult
    public mutating func precompose(_ layerIDs: Set<UUID>, in compositionID: UUID, name: String, movingAttributes: Bool) -> UUID? {
        guard let index = compositions.firstIndex(where: { $0.id == compositionID }) else { return nil }
        var outer = compositions[index]
        let selected = outer.layers.filter { layerIDs.contains($0.id) }
        guard !selected.isEmpty, movingAttributes || selected.count == 1 else { return nil }
        let ids = Set(selected.map(\.id))
        var inner = Composition(name: name, size: outer.size, frameRate: outer.frameRate, duration: outer.duration,
                                backgroundColor: outer.backgroundColor)
        inner.blendDomain = outer.blendDomain
        inner.motionBlur = outer.motionBlur
        inner.motionBlurEnabled = outer.motionBlurEnabled
        inner.folderID = outer.folderID
        inner.workArea = outer.workArea
        var replacement: Layer
        if movingAttributes {
            // Keep hidden dependency copies inside the new composition for selected layers that read
            // an outside parent, matte or effect input.
            var dependencies = ids, pending = selected
            let byID = Dictionary(outer.layers.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
            while let layer = pending.popLast() {
                for id in layer.layerInputs where dependencies.insert(id).inserted {
                    if let provider = byID[id] { pending.append(provider) }
                }
            }
            inner.layers = outer.layers.compactMap { layer in
                guard dependencies.contains(layer.id) else { return nil }
                var copy = layer
                if !ids.contains(copy.id) {
                    copy.switches.isVisible = false
                    copy.switches.isAudible = false
                    copy.switches.isSolo = false
                }
                return copy
            }
            replacement = Layer.precomp(inner, in: outer)
            if outer.layers.contains(where: { $0.switches.isSolo }) {
                replacement.switches.isSolo = selected.contains { $0.switches.isSolo }
            }
        } else {
            let layer = selected[0]
            // The original source clock stays inside. The outer layer reads it on composition time,
            // with its original start time so the existing appearance controls do not move.
            var source = Layer(name: layer.name, source: layer.source, startTime: layer.startTime,
                               inPoint: layer.inPoint, outPoint: layer.outPoint)
            source.stretch = layer.stretch
            source.timeRemap = layer.timeRemap
            source.isTimeRemapEnabled = layer.isTimeRemapEnabled
            // "Leave all attributes": the new composition is the size of the layer's own picture, so
            // the transform, masks and effects left outside keep meaning what they meant.
            inner.size = sourceSize(of: layer, in: outer)
            inner.layers = [source]
            replacement = layer
            replacement.name = name
            replacement.source = .precomp(compositionID: inner.id)
            replacement.stretch = 100
            replacement.isTimeRemapEnabled = true
            let first = Keyframe(time: -layer.startTime, value: .number(0))
            let last = Keyframe(time: outer.duration - layer.startTime, value: .number(outer.duration.seconds))
            replacement.timeRemap = AnimatedProperty(first.value, keyframes: [first, last])
        }
        if movingAttributes {
            // Surviving layers still need access to selected providers. Keep those providers available
            // as hidden layers, including any transitive dependencies within the selection.
            let selectedByID = Dictionary(selected.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
            var required = Set<UUID>()
            var pending = outer.layers.filter { !ids.contains($0.id) }.flatMap(\.layerInputs)
            while let id = pending.popLast() {
                if let provider = selectedByID[id], required.insert(id).inserted {
                    pending += provider.layerInputs
                }
            }
            outer.layers.removeAll { ids.contains($0.id) }
            let top = compositions[index].layers.prefix { !ids.contains($0.id) }.count
            outer.layers.insert(replacement, at: top)
            for var layer in selected where required.contains(layer.id) {
                layer.switches.isVisible = false
                layer.switches.isAudible = false
                layer.switches.isSolo = false
                outer.layers.append(layer)
            }
        } else if let layerIndex = outer.layerIndex(selected[0].id) {
            outer.layers[layerIndex] = replacement
        }
        compositions[index] = outer
        compositions.append(inner)
        return inner.id
    }

    /// Duplicates a composition and its animation, keeping external source references.
    @discardableResult
    public mutating func duplicateComposition(_ id: UUID) -> UUID? {
        guard let index = compositions.firstIndex(where: { $0.id == id }) else { return nil }
        var copy = compositions[index]
        copy.id = UUID()
        copy.name = Composition.duplicateName(copy.name)
        var map: [UUID: UUID] = [:]
        for layer in copy.layers { map[layer.id] = UUID() }
        for i in copy.layers.indices {
            var layer = copy.layers[i]
            layer.id = map[layer.id] ?? UUID()
            layer.parentID = layer.parentID.flatMap { map[$0] }
            if let provider = layer.matte?.layerID { layer.matte?.layerID = map[provider] ?? provider }
            layer.refreshElementIDs()
            layer.remapLayerInputs { map[$0] }
            copy.layers[i] = layer
        }
        for i in copy.markers.indices { copy.markers[i].id = UUID() }
        compositions.insert(copy, at: index + 1)
        return copy.id
    }

    /// Removes project items. Uses of removed sources remain visible in the timeline as offline items.
    /// Children of removed folders are moved to the closest surviving ancestor.
    public mutating func removeItems(_ ids: Set<UUID>) {
        let foldersByID = Dictionary(folders.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        func ancestor(_ id: UUID?) -> UUID? {
            var current = id, visited = Set<UUID>()
            while let value = current, ids.contains(value) {
                guard visited.insert(value).inserted else { return nil }
                current = foldersByID[value]?.parentID
            }
            return current
        }
        assets.removeAll { ids.contains($0.id) }
        compositions.removeAll { ids.contains($0.id) }
        folders.removeAll { ids.contains($0.id) }
        for i in folders.indices { folders[i].parentID = ancestor(folders[i].parentID) }
        for i in assets.indices { assets[i].folderID = ancestor(assets[i].folderID) }
        for i in compositions.indices { compositions[i].folderID = ancestor(compositions[i].folderID) }
    }

    /// Finds each layer whose footage source is the specified asset, in project and stack order.
    public func usages(ofAsset id: UUID) -> [(compositionID: UUID, layerID: UUID)] {
        compositions.flatMap { composition in
            composition.layers.compactMap { $0.source.assetID == id ? (composition.id, $0.id) : nil }
        }
    }

    /// Replaces the asset's footage and interpretation while preserving its id and bin placement.
    public mutating func replaceFootage(_ assetID: UUID, with asset: MediaAsset) {
        guard let index = assets.firstIndex(where: { $0.id == assetID }) else { return }
        var replacement = asset
        replacement.id = assetID
        replacement.folderID = assets[index].folderID
        assets[index] = replacement
    }
}

extension Layer {
    var layerInputs: [UUID] {
        var ids: [UUID] = []
        if let parentID { ids.append(parentID) }
        if let matte { ids.append(matte.layerID) }
        for effect in effects {
            for property in effect.params.values where property.kind == .layer {
                if let id = property.base.layerID { ids.append(id) }
                ids += property.keyframes.compactMap { $0.value.layerID }
            }
        }
        return ids
    }
}
