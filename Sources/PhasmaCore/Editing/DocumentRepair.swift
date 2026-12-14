import Foundation

extension Project {
    /// Returns a salvaged value and a list of changes made while repairing it. An absent footage
    /// source remains offline so it can be relinked.
    public func repaired() -> (project: Project, fixes: [ValidationIssue]) {
        var project = self
        var fixes: [ValidationIssue] = []
        if !project.audioSampleRate.isFinite || project.audioSampleRate <= 0 {
            project.audioSampleRate = 48_000
            fixes.append(.init(.warning, "Restored the project's audio sample rate."))
        }
        var items = Set<UUID>()
        for i in project.folders.indices where !items.insert(project.folders[i].id).inserted {
            project.folders[i].id = UUID()
            fixes.append(.init(.warning, "Replaced a duplicate folder id."))
        }
        let folderIDs = Set(project.folders.map(\.id))
        var folderGraph = RepairGraph()
        for i in project.folders.indices {
            let folder = project.folders[i]
            if let parent = folder.parentID, !folderIDs.contains(parent) || !folderGraph.add(from: folder.id, to: parent) {
                project.folders[i].parentID = nil
                fixes.append(.init(.warning, "Cleared an invalid parent of “\(folder.name)”."))
            }
        }
        for i in project.assets.indices {
            let old = project.assets[i]
            if !items.insert(old.id).inserted { project.assets[i].id = UUID() }
            if let folder = old.folderID, !folderIDs.contains(folder) { project.assets[i].folderID = nil }
            if old.info.audio?.sampleRate.isFinite == false { project.assets[i].info.audio?.sampleRate = 48_000 }
            if project.assets[i] != old { fixes.append(.init(.warning, "Repaired media information for “\(old.name)”."))
            }
        }

        var nesting = RepairGraph()
        for i in project.compositions.indices {
            var comp = project.compositions[i]
            if !items.insert(comp.id).inserted { comp.id = UUID() }
            if comp.size.isEmpty { comp.size = .hd1080 }
            if !comp.frameRate.isUsable { comp.frameRate = .fps30 }
            if !comp.duration.isDocumentTime || comp.duration <= .zero { comp.duration = comp.frameRate.frameDuration }
            if !comp.workArea.start.isDocumentTime || !comp.workArea.duration.isDocumentTime || comp.workArea.duration < .zero {
                comp.workArea = TimeRange(start: .zero, duration: comp.duration)
            }
            if !comp.backgroundColor.hasFiniteNumbers { comp.backgroundColor = comp.backgroundColor.repairingNumbers }
            if !comp.motionBlur.shutterAngle.isFinite { comp.motionBlur.shutterAngle = 180 }
            if !comp.motionBlur.shutterPhase.isFinite { comp.motionBlur.shutterPhase = -90 }
            if let folder = comp.folderID, !folderIDs.contains(folder) { comp.folderID = nil }
            comp.markers.repairMarkers()
            if comp != project.compositions[i] {
                fixes.append(.init(.warning, compositionID: comp.id, "Repaired settings or markers of “\(comp.name)”."))
            }
            var layerIDs = Set<UUID>()
            for j in comp.layers.indices where !layerIDs.insert(comp.layers[j].id).inserted {
                comp.layers[j].id = UUID()
                layerIDs.insert(comp.layers[j].id)
                fixes.append(.init(.warning, compositionID: comp.id, layerID: comp.layers[j].id, "Replaced a duplicate layer id."))
            }
            var parents = RepairGraph(), mattes = RepairGraph()
            for j in comp.layers.indices {
                let original = comp.layers[j]
                var layer = original
                if !layer.startTime.isDocumentTime { layer.startTime = .zero }
                if !layer.inPoint.isDocumentTime { layer.inPoint = .zero }
                if !layer.outPoint.isDocumentTime || layer.outPoint <= layer.inPoint {
                    if !(layer.inPoint + comp.frameRate.frameDuration).isDocumentTime { layer.inPoint = .zero }
                    layer.outPoint = layer.inPoint + comp.frameRate.frameDuration
                }
                if !layer.stretch.isFinite || layer.stretch == 0 || !(100 / abs(layer.stretch)).isFinite { layer.stretch = 100 }
                if let parent = layer.parentID, !layerIDs.contains(parent) || !parents.add(from: layer.id, to: parent) {
                    layer.parentID = nil
                }
                if let matte = layer.matte, !layerIDs.contains(matte.layerID) || !mattes.add(from: layer.id, to: matte.layerID) {
                    layer.matte = nil
                }
                switch layer.source {
                case .solid(var solid):
                    if solid.size.isEmpty { solid.size = comp.size }
                    if !solid.color.hasFiniteNumbers { solid.color = solid.color.repairingNumbers }
                    layer.source = .solid(solid)
                case .precomp(let nested):
                    if !nesting.add(from: comp.id, to: nested) { layer.source = .null }
                default: break
                }
                layer.repairElementIDs()
                var keyIDs = Set<UUID>()
                layer.mapStoredProperties { property in
                    var checkedIDs = keyIDs
                    if property.hasValidKeys(ids: &checkedIDs) { keyIDs = checkedIDs }
                    else { property.repair(ids: &keyIDs) }
                }
                layer.remapLayerInputs { layerIDs.contains($0) ? $0 : nil }
                if layer != original {
                    fixes.append(.init(.warning, compositionID: comp.id, layerID: layer.id, "Repaired links, times or values of “\(layer.name)”."))
                }
                comp.layers[j] = layer
            }
            project.compositions[i] = comp
        }
        return (project, fixes)
    }
}

private struct RepairGraph {
    var edges: [UUID: Set<UUID>] = [:]

    mutating func add(from source: UUID, to destination: UUID) -> Bool {
        var pending = [destination], visited = Set<UUID>()
        while let id = pending.popLast() {
            guard visited.insert(id).inserted else { continue }
            if id == source { return false }
            pending += edges[id] ?? []
        }
        edges[source, default: []].insert(destination)
        return true
    }
}

private extension Array where Element == Marker {
    mutating func repairMarkers() {
        removeAll { !$0.time.isDocumentTime }
        var seen = Set<UUID>()
        for i in indices {
            if !seen.insert(self[i].id).inserted { self[i].id = UUID() }
            if !self[i].duration.isDocumentTime || self[i].duration < .zero { self[i].duration = .zero }
        }
    }
}

private extension Layer {
    mutating func repairElementIDs() {
        markers.repairMarkers()
        var seen = Set<UUID>()
        for i in masks.indices where !seen.insert(masks[i].id).inserted { masks[i].id = UUID() }
        seen.removeAll()
        for i in effects.indices where !seen.insert(effects[i].id).inserted { effects[i].id = UUID() }
        seen.removeAll()
        if case .shape(var data) = source {
            func repair(_ items: inout [ShapeItem]) {
                for i in items.indices {
                    if !seen.insert(items[i].id).inserted { items[i].id = UUID() }
                    repair(&items[i].items)
                }
            }
            repair(&data.contents)
            source = .shape(data)
        } else if case .text(var data) = source {
            var selectors = Set<UUID>()
            for i in data.animators.indices {
                if !seen.insert(data.animators[i].id).inserted { data.animators[i].id = UUID() }
                for j in data.animators[i].selectors.indices where !selectors.insert(data.animators[i].selectors[j].id).inserted {
                    data.animators[i].selectors[j].id = UUID()
                }
            }
            source = .text(data)
        }
    }
}
