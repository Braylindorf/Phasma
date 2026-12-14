// OWNER: Shell workstream (W8). Where every panel group and divider goes for a layout and a window size:
// a pure function, so the arrangement (and what a divider drag does to it) is tested without a window.
import CoreGraphics
import Foundation

/// A draggable divider between groups.
public enum WorkspaceDivider: Hashable, Sendable {
    /// Between the left column and the centre.
    case left
    /// Between the centre and the right column.
    case right
    /// Above the bottom group.
    case bottom
    /// Between two stacked groups of the right column (the upper one named).
    case rightStack(PanelSlot)
}

public struct WorkspaceGeometry: Equatable, Sendable {
    public var groups: [PanelSlot: CGRect] = [:]
    public var dividers: [WorkspaceDivider: CGRect] = [:]

    public static let minimumCenterWidth: CGFloat = 320
    public static let minimumTopHeight: CGFloat = 200

    /// Frames for `layout` in a flipped `size` (y down). `header` is a collapsed group's height.
    public static func frames(for layout: WorkspaceLayout, in size: CGSize, maximized: PanelSlot?, header: CGFloat = 30) -> WorkspaceGeometry {
        var result = WorkspaceGeometry()
        guard size.width > 0, size.height > 0 else { return result }
        if let maximized, !layout.panels(in: maximized).isEmpty {
            result.groups[maximized] = CGRect(origin: .zero, size: size)
            return result
        }
        let line: CGFloat = 1
        let present = { (slot: PanelSlot) in !layout.panels(in: slot).isEmpty }
        let hasBottom = present(.bottom)
        var topHeight = size.height
        if hasBottom {
            let bottom: CGFloat = layout.collapsed.contains(.bottom) ? header
                : min(max((size.height * layout.bottomFraction).rounded(), header), max(size.height - minimumTopHeight, header))
            topHeight = max(size.height - bottom - line, 0)
            result.dividers[.bottom] = CGRect(x: 0, y: topHeight, width: size.width, height: line)
            result.groups[.bottom] = CGRect(x: 0, y: topHeight + line, width: size.width, height: size.height - topHeight - line)
        }
        let rightSlots = [PanelSlot.rightTop, .rightMiddle, .rightBottom].filter(present)
        let hasLeft = present(.left) && !layout.collapsed.contains(.left)
        let hasRight = !rightSlots.isEmpty
        let maxSide = max((size.width - minimumCenterWidth) / 2, 160)
        let leftWidth = hasLeft ? min(max(CGFloat(layout.leftWidth), 200), maxSide) : 0
        let rightWidth = hasRight ? min(max(CGFloat(layout.rightWidth), 200), maxSide) : 0
        var x: CGFloat = 0
        if hasLeft {
            result.groups[.left] = CGRect(x: 0, y: 0, width: leftWidth, height: topHeight)
            result.dividers[.left] = CGRect(x: leftWidth, y: 0, width: line, height: topHeight)
            x = leftWidth + line
        }
        let centerWidth = max(size.width - x - (hasRight ? rightWidth + line : 0), 0)
        result.groups[.center] = CGRect(x: x, y: 0, width: centerWidth, height: topHeight)
        if hasRight {
            let columnX = x + centerWidth + line
            result.dividers[.right] = CGRect(x: x + centerWidth, y: 0, width: line, height: topHeight)
            // Collapsed groups keep their header; the rest share what's left by weight.
            let lines = CGFloat(rightSlots.count - 1) * line
            let collapsedHeight = CGFloat(rightSlots.filter { layout.collapsed.contains($0) }.count) * header
            let expanded = rightSlots.filter { !layout.collapsed.contains($0) }
            let totalWeight = expanded.reduce(0) { $0 + max(layout.rightWeights[$1] ?? 1.0 / 3.0, 0.05) }
            let free = max(topHeight - lines - collapsedHeight, 0)
            var y: CGFloat = 0
            for (index, slot) in rightSlots.enumerated() {
                let isLast = index == rightSlots.count - 1
                var height: CGFloat = layout.collapsed.contains(slot) ? header
                    : (free * CGFloat(max(layout.rightWeights[slot] ?? 1.0 / 3.0, 0.05)) / CGFloat(max(totalWeight, 0.0001))).rounded()
                if isLast { height = max(topHeight - y, 0) }
                result.groups[slot] = CGRect(x: columnX, y: y, width: rightWidth, height: height)
                y += height
                if !isLast {
                    result.dividers[.rightStack(slot)] = CGRect(x: columnX, y: y, width: rightWidth, height: line)
                    y += line
                }
            }
        }
        return result
    }

    /// The layout after dragging `divider` by `delta` points (x for column dividers, y for the others).
    public static func dragging(_ divider: WorkspaceDivider, by delta: CGFloat, from start: WorkspaceLayout, in size: CGSize,
                                header: CGFloat = 30) -> WorkspaceLayout {
        var layout = start
        switch divider {
        case .left:
            layout.leftWidth = Double(max(start.leftWidth + Double(delta), 200))
        case .right:
            layout.rightWidth = Double(max(start.rightWidth - Double(delta), 200))
        case .bottom:
            guard size.height > 0 else { return layout }
            let current = (size.height * start.bottomFraction).rounded()
            let next = min(max(current - delta, header), max(size.height - minimumTopHeight, header))
            layout.bottomFraction = Double(next / size.height)
            layout.collapsed.remove(.bottom)
        case .rightStack(let upper):
            let geometry = frames(for: start, in: size, maximized: nil, header: header)
            let stack = [PanelSlot.rightTop, .rightMiddle, .rightBottom].filter { geometry.groups[$0] != nil }
            guard let i = stack.firstIndex(of: upper), i + 1 < stack.count,
                  let a = geometry.groups[upper]?.height, let b = geometry.groups[stack[i + 1]]?.height else { return layout }
            let lower = stack[i + 1]
            let minimum = header + 40
            let d = min(max(delta, minimum - a), b - minimum)
            let expanded = stack.filter { !start.collapsed.contains($0) }
            var heights: [PanelSlot: CGFloat] = [:]
            for slot in expanded { heights[slot] = geometry.groups[slot]?.height ?? 0 }
            if heights[upper] != nil { heights[upper] = a + d }
            if heights[lower] != nil { heights[lower] = b - d }
            let total = heights.values.reduce(0, +)
            guard total > 0 else { return layout }
            for (slot, height) in heights { layout.rightWeights[slot] = Double(height / total) }
        }
        return layout
    }
}
