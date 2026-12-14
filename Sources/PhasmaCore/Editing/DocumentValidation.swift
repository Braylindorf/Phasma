import Foundation

struct DocumentValidation {
    let project: Project

    func issues() -> [ValidationIssue] {
        var issues: [ValidationIssue] = []
        var itemIDs = Set<UUID>()
        for id in project.folders.map(\.id) + project.compositions.map(\.id) + project.assets.map(\.id) {
            if !itemIDs.insert(id).inserted { issues.append(.init(.error, "Two project items share an id.")) }
        }
        if !project.audioSampleRate.isFinite || project.audioSampleRate <= 0 {
            issues.append(.init(.error, "The project has an invalid audio sample rate."))
        }
        let folders = Set(project.folders.map(\.id)), assets = Set(project.assets.map(\.id))
        let comps = Set(project.compositions.map(\.id))
        let folderLinks = project.folders.compactMap { folder in folder.parentID.map { (folder.id, $0) } }
        if folderLinks.contains(where: { !folders.contains($0.1) }) || Self.hasCycle(folderLinks) {
            issues.append(.init(.error, "The project has an invalid folder link."))
        }
        for asset in project.assets {
            if let folder = asset.folderID, !folders.contains(folder) {
                issues.append(.init(.error, "“\(asset.name)” has a missing folder."))
            }
            if asset.info.audio?.sampleRate.isFinite == false {
                issues.append(.init(.error, "“\(asset.name)” has an invalid audio sample rate."))
            }
        }

        var precomps: [(UUID, UUID)] = []
        for composition in project.compositions {
            func add(_ message: String, layer: UUID? = nil, severity: ValidationIssue.Severity = .error) {
                issues.append(.init(severity, compositionID: composition.id, layerID: layer, message))
            }
            if composition.size.isEmpty || !composition.duration.isDocumentTime || composition.duration <= .zero
                || !composition.frameRate.isUsable {
                add("“\(composition.name)” has an invalid size, frame rate or duration.")
            }
            if !composition.backgroundColor.hasFiniteNumbers || !composition.motionBlur.shutterAngle.isFinite
                || !composition.motionBlur.shutterPhase.isFinite {
                add("“\(composition.name)” has a non-finite setting.")
            }
            if let folder = composition.folderID, !folders.contains(folder) { add("“\(composition.name)” has a missing folder.") }
            if !composition.workArea.start.isDocumentTime || !composition.workArea.duration.isDocumentTime
                || composition.workArea.duration < .zero || !Self.validMarkers(composition.markers) {
                add("“\(composition.name)” has an invalid work area or marker.")
            }
            var layerIDs = Set<UUID>()
            layerIDs.reserveCapacity(composition.layers.count)
            var parents: [(UUID, UUID)] = [], mattes: [(UUID, UUID)] = []
            for layer in composition.layers where !layerIDs.insert(layer.id).inserted {
                add("Two layers of “\(composition.name)” share an id.", layer: layer.id)
            }
            for layer in composition.layers {
                if !layer.startTime.isDocumentTime || !layer.inPoint.isDocumentTime || !layer.outPoint.isDocumentTime
                    || layer.inPoint >= layer.outPoint || layer.stretch == 0 || !layer.stretch.isFinite
                    || !(100 / abs(layer.stretch)).isFinite {
                    add("“\(layer.name)” has an invalid time range or stretch.", layer: layer.id)
                }
                if let parent = layer.parentID {
                    if layerIDs.contains(parent) { parents.append((layer.id, parent)) }
                    else { add("“\(layer.name)” has a missing parent.", layer: layer.id) }
                }
                if let provider = layer.matte?.layerID {
                    if layerIDs.contains(provider) { mattes.append((layer.id, provider)) }
                    else { add("“\(layer.name)” has a missing matte.", layer: layer.id) }
                }
                switch layer.source {
                case .footage(let id) where !assets.contains(id):
                    add("“\(layer.name)” uses a file that isn't in the project.", layer: layer.id, severity: .warning)
                case .precomp(let id):
                    if comps.contains(id) { precomps.append((composition.id, id)) }
                    else { add("“\(layer.name)” shows a composition that isn't in the project.", layer: layer.id, severity: .warning) }
                case .solid(let solid) where solid.size.isEmpty || !solid.color.hasFiniteNumbers:
                    add("“\(layer.name)” has an invalid solid size or color.", layer: layer.id)
                default: break
                }
                for effect in layer.effects where EffectCatalog.descriptor(for: effect.typeID) == nil {
                    add("“\(layer.name)” has an effect this version doesn't know (\(effect.typeID)).", layer: layer.id, severity: .warning)
                }
                if !Self.unique(layer.masks) || !Self.unique(layer.effects) || !Self.validMarkers(layer.markers)
                    || !layer.hasUniqueSourceIDs {
                    add("“\(layer.name)” has duplicate element ids or an invalid marker.", layer: layer.id)
                }
                for path in layer.invalidPropertyPaths {
                    add("“\(layer.name)” has invalid values or keyframes at \(path).", layer: layer.id)
                }
            }
            if Self.hasCycle(parents) { add("“\(composition.name)” has a parenting loop.") }
            if Self.hasCycle(mattes) { add("“\(composition.name)” has a track matte loop.") }
        }
        if Self.hasCycle(precomps) { issues.append(.init(.error, "A composition contains itself through nesting.")) }
        return issues
    }

    static func unique<T: Identifiable>(_ values: [T]) -> Bool {
        values.count < 2 || Set(values.map(\.id)).count == values.count
    }

    private static func validMarkers(_ markers: [Marker]) -> Bool {
        unique(markers) && markers.allSatisfy { $0.time.isDocumentTime && $0.duration.isDocumentTime && $0.duration >= .zero }
    }

    static func hasCycle(_ links: [(UUID, UUID)]) -> Bool {
        guard !links.isEmpty else { return false }
        var incoming: [UUID: Int] = [:], outgoing: [UUID: [UUID]] = [:]
        for (from, to) in links {
            outgoing[from, default: []].append(to)
            incoming[to, default: 0] += 1
        }
        var ready = outgoing.keys.filter { incoming[$0] == nil }
        var removed = 0
        while let from = ready.popLast() {
            for to in outgoing[from] ?? [] {
                removed += 1
                incoming[to, default: 0] -= 1
                if incoming[to] == 0 { ready.append(to) }
            }
        }
        return removed < links.count
    }
}

extension FrameRate {
    var isUsable: Bool {
        numerator > 0 && denominator > 0 && denominator < Int64.max / MediaTime.ticksPerSecond
            && numerator <= MediaTime.ticksPerSecond * Int64(denominator)
    }
}

private extension Layer {
    var hasUniqueSourceIDs: Bool {
        switch source {
        case .shape(let data):
            var pending = data.contents, seen = Set<UUID>()
            while let item = pending.popLast() {
                if !seen.insert(item.id).inserted { return false }
                pending += item.items
            }
            return true
        case .text(let data):
            return DocumentValidation.unique(data.animators) && DocumentValidation.unique(data.animators.flatMap(\.selectors))
        default: return true
        }
    }
}
