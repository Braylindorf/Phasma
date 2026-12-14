import Foundation

extension Composition {
    /// Appends a mask to the layer, giving the copy fresh ids.
    public mutating func addMask(_ mask: Mask, to layer: UUID) {
        updateLayer(layer) { target in
            var mask = mask
            if target.masks.contains(where: { $0.id == mask.id }) { mask.id = UUID() }
            mask.mapProperties { $0.refreshKeyIDs() }
            target.masks.append(mask)
        }
    }

    /// Removes the selected masks, preserving the order of the others.
    public mutating func removeMasks(_ ids: Set<UUID>, from layer: UUID) {
        updateLayer(layer) { $0.masks.removeAll { ids.contains($0.id) } }
    }

    /// Inserts an effect at a stack index, or at the end when no index is supplied.
    public mutating func addEffect(_ effect: EffectInstance, to layer: UUID, at index: Int? = nil) {
        updateLayer(layer) { target in
            var effect = effect
            if target.effects.contains(where: { $0.id == effect.id }) { effect.id = UUID() }
            effect.params.editValues { $0.refreshKeyIDs() }
            target.effects.insert(effect, at: min(max(index ?? target.effects.count, 0), target.effects.count))
        }
    }

    /// Removes effects by instance id.
    public mutating func removeEffects(_ ids: Set<UUID>, from layer: UUID) {
        updateLayer(layer) { $0.effects.removeAll { ids.contains($0.id) } }
    }

    /// Places the effect at a new index in the resulting stack.
    public mutating func moveEffect(_ id: UUID, to index: Int, in layer: UUID) {
        updateLayer(layer) { target in
            guard let from = target.effects.firstIndex(where: { $0.id == id }) else { return }
            let effect = target.effects.remove(at: from)
            target.effects.insert(effect, at: min(max(index, 0), target.effects.count))
        }
    }

    /// Inserts an item at the root or in the indicated shape group.
    public mutating func insertShapeItem(_ item: ShapeItem, into groupPath: [UUID], at index: Int?, layer: UUID) {
        updateLayer(layer) { target in
            guard case .shape(var data) = target.source else { return }
            func occupied(_ items: [ShapeItem], _ id: UUID) -> Bool {
                items.contains { $0.id == id || occupied($0.items, id) }
            }
            func collides(_ item: ShapeItem, seen: inout Set<UUID>) -> Bool {
                !seen.insert(item.id).inserted || occupied(data.contents, item.id)
                    || item.items.contains { collides($0, seen: &seen) }
            }
            var item = item, seen = Set<UUID>()
            if collides(item, seen: &seen) { item.refreshIDs() }
            item.mapProperties { $0.refreshKeyIDs() }
            func insert(_ items: inout [ShapeItem]) {
                items.insert(item, at: min(max(index ?? items.count, 0), items.count))
            }
            if groupPath.isEmpty { insert(&data.contents) }
            else {
                _ = Layer.updateShapeItem(in: &data.contents, ids: groupPath.map(\.uuidString)[...]) { group in
                    if group.type == .group { insert(&group.items) }
                }
            }
            target.source = .shape(data)
        }
    }

    /// Removes selected shape items, including whole selected groups.
    public mutating func removeShapeItems(_ ids: Set<UUID>, layer: UUID) {
        updateLayer(layer) { target in
            guard case .shape(var data) = target.source else { return }
            func remove(_ items: inout [ShapeItem]) {
                items.removeAll { ids.contains($0.id) }
                for i in items.indices { remove(&items[i].items) }
            }
            remove(&data.contents)
            target.source = .shape(data)
        }
    }

    /// Appends a text animator and its range selectors.
    public mutating func addTextAnimator(_ animator: TextAnimator, to layer: UUID) {
        updateLayer(layer) { target in
            guard case .text(var data) = target.source else { return }
            var animator = animator
            if data.animators.contains(where: { $0.id == animator.id }) { animator.id = UUID() }
            var seen = Set(data.animators.flatMap { $0.selectors.map(\.id) })
            for i in animator.selectors.indices where !seen.insert(animator.selectors[i].id).inserted {
                animator.selectors[i].id = UUID()
            }
            animator.mapProperties { $0.refreshKeyIDs() }
            data.animators.append(animator)
            target.source = .text(data)
        }
    }
}
