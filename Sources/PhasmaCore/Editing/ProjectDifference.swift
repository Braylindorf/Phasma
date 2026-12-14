import Foundation

struct ProjectDifference {
    let old: Project
    let new: Project

    private typealias Damage = ChangeSet.CompositionChange

    func changes() -> ChangeSet {
        if old.audioSampleRate != new.audioSampleRate { return .everything }
        let before = byID(old.compositions), after = byID(new.compositions)
        let assets = changedAssets()
        var damage: [UUID: Damage] = [:]
        var outgoing: [UUID: [(UUID, Layer)]] = [:]
        var expressionCompositions = Set<UUID>()
        for id in Set(before.keys).union(after.keys) {
            guard let a = before[id], let b = after[id] else {
                let layers = before[id]?.layers ?? after[id]?.layers ?? []
                damage[id] = Damage(layerIDs: Set(layers.map(\.id)), isStructural: true)
                continue
            }
            let direct = difference(a, b, changing: assets)
            if let direct { damage[id] = direct }
            let versions = a.layers == b.layers ? [b.layers] : [a.layers, b.layers]
            for layers in versions {
                for layer in layers {
                    if let nested = layer.source.compositionID { outgoing[nested, default: []].append((id, layer)) }
                    // Expressions can read other layers, compositions and times.
                    if !expressionCompositions.contains(id) && layer.hasUnboundedExpressions {
                        expressionCompositions.insert(id)
                    }
                }
            }
        }
        if !damage.isEmpty || !assets.isEmpty {
            for id in expressionCompositions {
                var change = damage[id] ?? Damage()
                change.timeRanges = nil
                damage[id] = change
            }
        }

        // Settle dependency order so each range is propagated once, even through a diamond of precomps.
        var incoming: [UUID: Int] = [:]
        for edges in outgoing.values {
            for (container, _) in edges { incoming[container, default: 0] += 1 }
        }
        let all = Set(before.keys).union(after.keys).union(outgoing.keys)
        var queue = Array(all.filter { incoming[$0] == nil })
        var settled = Set<UUID>()
        while let id = queue.popLast() {
            settled.insert(id)
            for (container, layer) in outgoing[id] ?? [] {
                if let child = damage[id] {
                    var parent = damage[container] ?? Damage(timeRanges: [])
                    parent.layerIDs.insert(layer.id)
                    parent.add(mapped(child.timeRanges, through: layer, nestedDuration: after[id]?.duration ?? before[id]?.duration))
                    if let comp = after[container] ?? before[container],
                       comp.layers.contains(where: { $0.layerInputs.contains(layer.id) }) {
                        parent.timeRanges = nil
                    }
                    damage[container] = parent
                }
                incoming[container, default: 0] -= 1
                if incoming[container] == 0 { queue.append(container) }
            }
        }
        // Invalid graphs can occur while repairing a file. Avoid looping and conservatively invalidate.
        if !damage.isEmpty {
            for id in all.subtracting(settled) {
                var change = damage[id] ?? Damage()
                change.timeRanges = nil
                damage[id] = change
            }
        }
        for (id, change) in damage {
            if let ranges = change.timeRanges { damage[id]?.timeRanges = Self.union(ranges) }
        }
        return ChangeSet(compositions: damage, assetIDs: assets)
    }

    private func changedAssets() -> Set<UUID> {
        if old.assets == new.assets { return [] }
        let a = byID(old.assets), b = byID(new.assets)
        return Set(a.keys).union(b.keys).filter { a[$0] != b[$0] }
    }

    private func difference(_ a: Composition, _ b: Composition, changing assets: Set<UUID>) -> Damage? {
        if a == b && assets.isEmpty { return nil }
        var settings = a
        settings.layers = b.layers
        let settingsChanged = settings != b
        let reordered = !a.layers.elementsEqual(b.layers, by: { $0.id == $1.id })
        var result = Damage(timeRanges: settingsChanged ? nil : [], isStructural: settingsChanged || reordered)
        var changedLayers = Set<UUID>()
        func compare(_ id: UUID, _ left: Layer?, _ right: Layer?) {
            let assetChanged = !assets.isEmpty && [left?.source.assetID, right?.source.assetID].contains { $0.map(assets.contains) ?? false }
            guard left != right || assetChanged else { return }
            result.layerIDs.insert(id)
            var ranges = [left?.range, right?.range].compactMap { $0 }
            if let left, let right {
                if left.parentID != right.parentID || left.matte != right.matte || left.source.kindName != right.source.kindName {
                    result.isStructural = true
                }
                let (properties, appearance) = propertyDifference(left, right)
                for path in properties.keys { result.properties.insert(.init(compositionID: b.id, layerID: id, path: path)) }
                if !appearance && !assetChanged {
                    ranges = properties.values.flatMap { $0 }
                }
                if left.switches.isSolo != right.switches.isSolo { result.timeRanges = nil }
            } else if (left ?? right)?.switches.isSolo == true {
                result.timeRanges = nil
            }
            result.add(ranges)
            changedLayers.insert(id)
        }
        if reordered {
            let aLayers = byID(a.layers), bLayers = byID(b.layers)
            for id in Set(aLayers.keys).union(bLayers.keys) { compare(id, aLayers[id], bLayers[id]) }
            // Only layers whose relative order inverted can change how overlapping pictures composite.
            let previousIndex = Dictionary(a.layers.enumerated().map { ($0.element.id, $0.offset) }, uniquingKeysWith: { a, _ in a })
            let retained = b.layers.filter { previousIndex[$0.id] != nil }
            var highest = -1
            for (index, layer) in retained.enumerated() {
                guard let previous = previousIndex[layer.id] else { continue }
                if previous < highest {
                    for other in retained[..<index] where (previousIndex[other.id] ?? -1) > previous {
                        result.layerIDs.insert(layer.id)
                        result.layerIDs.insert(other.id)
                        if let overlap = layer.range.intersection(other.range) { result.add([overlap]) }
                    }
                }
                highest = max(highest, previous)
            }
        } else {
            for (left, right) in zip(a.layers, b.layers) { compare(left.id, left, right) }
        }

        // A parent is sampled even outside its own active range. Other layer inputs also influence
        // the consumer, so use the consumer's span if the direct range cannot bound that influence.
        if !changedLayers.isEmpty {
            for layers in [a.layers, b.layers] {
                var consumers: [UUID: [Layer]] = [:]
                for layer in layers {
                    for id in layer.layerInputs { consumers[id, default: []].append(layer) }
                }
                var pending = Array(changedLayers), visited = Set<UUID>()
                while let changed = pending.popLast() {
                    guard visited.insert(changed).inserted else { continue }
                    for consumer in consumers[changed] ?? [] {
                        result.add([consumer.range])
                        pending.append(consumer.id)
                    }
                }
                if layers == b.layers { break }
            }
        }
        if result.layerIDs.isEmpty && !result.isStructural { return nil }
        result.timeRanges = result.timeRanges.map(Self.union)
        return result
    }

    /// Returns changed addresses with their key damage, plus whether any non-property field changed.
    private func propertyDifference(_ a: Layer, _ b: Layer) -> ([PropertyPath: [TimeRange]], Bool) {
        var left: [PropertyPath: AnimatedProperty] = [:], right: [PropertyPath: AnimatedProperty] = [:]
        a.visitStoredProperties { left[$0] = $1 }
        b.visitStoredProperties { right[$0] = $1 }
        var damage: [PropertyPath: [TimeRange]] = [:]
        for path in Set(left.keys).union(right.keys) {
            let x = left[path], y = right[path]
            guard x != y else { continue }
            guard let x, let y, x.base == y.base, x.isSpatial == y.isSpatial, x.expression == y.expression,
                  x.isAnimated, y.isAnimated else {
                damage[path] = [a.range, b.range]
                continue
            }
            damage[path] = differingKeys(x, y, in: a) + differingKeys(y, x, in: b)
        }
        var metadataA = a, metadataB = b
        metadataA.mapStoredProperties { $0 = .number(0) }
        metadataB.mapStoredProperties { $0 = .number(0) }
        return (damage, metadataA != metadataB)
    }

    private func differingKeys(_ a: AnimatedProperty, _ b: AnimatedProperty, in layer: Layer) -> [TimeRange] {
        var result: [TimeRange] = []
        var other = 0
        let otherKeys = b.keyframes
        for (i, key) in a.keyframes.enumerated() {
            while other < otherKeys.count && otherKeys[other].time < key.time { other += 1 }
            if other < otherKeys.count && otherKeys[other] == key { continue }
            let start = i > 0 ? max(layer.inPoint, layer.startTime + a.keyframes[i - 1].time) : layer.inPoint
            let end = i + 1 < a.keyframes.count ? min(layer.outPoint, layer.startTime + a.keyframes[i + 1].time) : layer.outPoint
            if start < end { result.append(TimeRange(start: start, end: end)) }
        }
        return result
    }

    private func mapped(_ ranges: [TimeRange]?, through layer: Layer, nestedDuration: MediaTime?) -> [TimeRange]? {
        guard let ranges, !layer.isTimeRemapEnabled, layer.stretch.isFinite, layer.stretch != 0 else { return nil }
        if layer.stretch < 0 && nestedDuration == nil { return nil }
        guard layer.inPoint.isDocumentTime, layer.outPoint.isDocumentTime, layer.startTime.isDocumentTime else { return nil }
        let length = nestedDuration ?? .zero
        func boundary(_ predicate: (MediaTime) -> Bool) -> MediaTime {
            var lo = layer.inPoint.ticks, hi = layer.outPoint.ticks
            while lo < hi {
                let mid = lo + (hi - lo) / 2
                let time = layer.sourceTime(at: MediaTime(ticks: mid), sourceDuration: length)
                if predicate(time) { hi = mid } else { lo = mid + 1 }
            }
            return MediaTime(ticks: lo)
        }
        return ranges.compactMap { range in
            let start: MediaTime, end: MediaTime
            if layer.stretch > 0 {
                start = boundary { $0 >= range.start }
                end = boundary { $0 >= range.end }
            } else {
                start = boundary { $0 < range.end }
                end = boundary { $0 < range.start }
            }
            return start < end ? TimeRange(start: start, end: end) : nil
        }
    }

    private func byID<T: Identifiable>(_ items: [T]) -> [T.ID: T] {
        Dictionary(items.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
    }

    private static func union(_ ranges: [TimeRange]) -> [TimeRange] {
        var result: [TimeRange] = []
        for range in ranges.sorted(by: { $0.start < $1.start }) where !range.isEmpty {
            if let last = result.last, last.end >= range.start {
                result[result.count - 1] = TimeRange(start: last.start, end: max(last.end, range.end))
            } else {
                result.append(range)
            }
        }
        return result
    }
}

private extension ChangeSet.CompositionChange {
    mutating func add(_ ranges: [TimeRange]?) {
        if let ranges { timeRanges?.append(contentsOf: ranges) }
        else { timeRanges = nil }
    }
}
