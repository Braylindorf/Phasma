import PhasmaCore

/// Word pieces and lines are measured in the shaped layout, before any animator moves them.
struct TextGroups {
    struct Group {
        let pivot: Vec2
        let representative: Int
        let units: Range<Int>
    }

    let groups: [Group]
    /// A word animator uses the character pivot for units outside a word.
    let membership: [Int]

    init(_ data: CachedTextLayout, byWord: Bool) {
        struct Address: Hashable {
            let line: Int
            let word: Int
        }
        struct Extent {
            var minX = Double.infinity
            var maxX = -Double.infinity
            var first = Int.max
            var last = 0
            var firstNonspace = Int.max
            var representative: Int
            let line: Int
        }

        let layout = data.layout
        var indices: [Address: Int] = [:]
        var extents: [Extent] = []
        var membership: [Int] = []
        membership.reserveCapacity(layout.glyphs.count)
        for i in layout.glyphs.indices {
            let glyph = layout.glyphs[i]
            let units = data.intervals[i]
            guard let first = units.first else { membership.append(-1); continue }
            let word = byWord ? data.units.words[first] : 0
            guard word >= 0 else { membership.append(-1); continue }
            let address = Address(line: glyph.line, word: word)
            let group: Int
            if let existing = indices[address] {
                group = existing
            } else {
                group = extents.count
                indices[address] = group
                extents.append(Extent(representative: i, line: glyph.line))
            }
            membership.append(group)
            let start = glyph.origin.x, end = start + glyph.advance
            extents[group].minX = min(extents[group].minX, start, end)
            extents[group].maxX = max(extents[group].maxX, start, end)
            extents[group].first = min(extents[group].first, first)
            extents[group].last = max(extents[group].last, units.upperBound)
            if let ink = units.first(where: { data.units.nonspace[$0] >= 0 }), ink < extents[group].firstNonspace {
                extents[group].firstNonspace = ink
                extents[group].representative = i
            }
        }
        self.membership = membership
        groups = extents.map { extent in
            let line = layout.lines[extent.line]
            let x = byWord ? (extent.minX + extent.maxX) * 0.5 : (line.minX + line.maxX) * 0.5
            return Group(pivot: Vec2(x, line.baseline), representative: extent.representative,
                         units: extent.first..<extent.last)
        }
    }
}
