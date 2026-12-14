// OWNER: Timeline workstream. The graph editor's geometry: which curves show, where each sample, key and
// Bézier handle sits, and what dragging a handle means as a `TemporalEase`. Every curve is sampled from
// the one sampler the renderer evaluates — `AnimatedProperty.value(at:)` and `velocity(at:)` — so there
// is no second easing implementation here. A pure value: drawing, hit-testing and the tests share it.
import CoreGraphics
import Foundation
import PhasmaCore

/// Which graph shows.
enum GraphMode: String, CaseIterable, Hashable {
    /// After Effects' choice: the speed graph for spatial properties, the value graph for the rest.
    case auto
    case value
    case speed

    var name: String {
        switch self {
        case .auto: "Auto-Select Graph Type"
        case .value: "Value Graph"
        case .speed: "Speed Graph"
        }
    }
}

/// One property in the graph.
struct GraphProperty: Hashable {
    var layerID: UUID
    var path: PropertyPath
    var name: String
    var spec: PropertySpec
    var property: AnimatedProperty
    /// The layer's start time: key times are layer time, the graph's x is composition time.
    var startTime: MediaTime
    /// True when this property shows its speed rather than its value.
    var showsSpeed: Bool

    /// Number kinds draw curves; other kinds (colours, paths, text) are listed but have no graph.
    var isGraphable: Bool { [.number, .vec2, .vec3].contains(property.kind) && property.keyframes.count > 0 }

    /// The curves this property draws: one per dimension, or one speed for a spatial property.
    var dimensions: [Int?] {
        guard isGraphable else { return [] }
        if showsSpeed && property.isSpatial { return [nil] }
        return Array(0..<property.kind.dimensions)
    }

    /// The scale it is drawn against: properties share one when they show the same thing in the same unit.
    /// X, Y and Z Position (Separate Dimensions) are pixels, so they share one axis.
    var scaleKey: GraphScaleKey { GraphScaleKey(unit: spec.unit, speed: showsSpeed) }

    /// The dimension a separated Position property stands for (0 X, 1 Y, 2 Z), else nil.
    var positionDimension: Int? {
        switch path {
        case .xPosition: 0
        case .yPosition: 1
        case .zPosition: 2
        default: nil
        }
    }

    /// The name of one curve. `short`: just the axis of a vector's dimension or of a Position dimension
    /// (X, Y, Z), for a graph of one property or of Position's dimensions alone; otherwise with the
    /// property's name ("Scale X", "X Position", "Opacity").
    func curveName(dimension: Int?, short: Bool = true) -> String {
        let axes = ["X", "Y", "Z", "W"]
        if let d = positionDimension { return short ? axes[d] : spec.name }
        if let dimension, property.kind.dimensions > 1 {
            let axis = axes[min(dimension, axes.count - 1)]
            return short ? axis : "\(spec.name) \(axis)"
        }
        return spec.name
    }
}

struct GraphScaleKey: Hashable {
    var unit: PropertyUnit
    var speed: Bool

    var suffix: String {
        let base: String = switch unit {
        case .pixels: "px"
        case .percent: "%"
        case .degrees: "°"
        case .seconds: "s"
        case .decibels: "dB"
        case .frames: "f"
        case .none: ""
        }
        return speed ? (base.isEmpty ? "/s" : "\(base)/s") : base
    }
}

/// A key's side, for handles.
enum GraphSide: Hashable { case incoming, outgoing }

/// A Bézier handle in the graph.
struct GraphHandle: Hashable {
    var key: KeyframeLocator
    var keyIndex: Int
    var side: GraphSide
    /// The curve it belongs to (nil = a spatial property's speed).
    var dimension: Int?
    var property: Int
    /// Where the key's point is and where the handle's end is, in canvas points.
    var anchor: CGPoint
    var point: CGPoint
}

/// A key's point in the graph.
struct GraphPoint: Hashable {
    var key: KeyframeLocator
    var keyIndex: Int
    var dimension: Int?
    var property: Int
    var point: CGPoint
}

/// The graph's mapping between (time, value) and points.
struct GraphGeometry {
    var layout: TimelineLayout
    /// The plot area in time-canvas points.
    var plot: CGRect
    /// The value range shown, per scale.
    var ranges: [GraphScaleKey: ClosedRange<Double>]

    func y(_ value: Double, _ scale: GraphScaleKey) -> CGFloat {
        guard let range = ranges[scale], range.upperBound > range.lowerBound else { return plot.midY }
        let t = (value - range.lowerBound) / (range.upperBound - range.lowerBound)
        return plot.maxY - CGFloat(t) * plot.height
    }

    func value(atY y: CGFloat, _ scale: GraphScaleKey) -> Double {
        guard let range = ranges[scale], range.upperBound > range.lowerBound, plot.height > 0 else { return 0 }
        return range.lowerBound + Double((plot.maxY - y) / plot.height) * (range.upperBound - range.lowerBound)
    }

    /// Value units per point vertically.
    func valuePerPoint(_ scale: GraphScaleKey) -> Double {
        guard let range = ranges[scale], plot.height > 0 else { return 1 }
        return (range.upperBound - range.lowerBound) / Double(plot.height)
    }
}

enum GraphModel {
    /// The properties to graph: the selected property rows, or (when none) the animated properties of
    /// the selected layers that are open in the outline. Either way the properties of the selected keys
    /// join them, so a property row selected earlier (even one with no keys) never hides the curves of
    /// the keys picked since.
    static func properties(in composition: Composition, selection: Selection, rows: [TimelineRow], mode: GraphMode) -> [GraphProperty] {
        var addresses: [(UUID, PropertyPath)] = []
        let selectedPaths = selection.properties.filter { $0.compositionID == composition.id }
        let keyedPaths = Set(selection.keyframes.map(\.address).filter { $0.compositionID == composition.id })
        // In outline order.
        for row in rows where row.kind == .property {
            let address = PropertyAddress(compositionID: composition.id, layerID: row.layerID, path: row.path)
            let shown = selectedPaths.isEmpty
                ? selection.layerIDs.contains(row.layerID) && composition.layer(row.layerID)?.property(at: row.path)?.isAnimated == true
                : selectedPaths.contains(address)
            if shown || keyedPaths.contains(address) { addresses.append((row.layerID, row.path)) }
        }
        return addresses.compactMap { layerID, path in
            guard let layer = composition.layer(layerID), let property = layer.property(at: path), let spec = layer.spec(at: path) else { return nil }
            let speed: Bool = switch mode {
            case .auto: property.isSpatial
            case .value: false
            case .speed: true
            }
            return GraphProperty(layerID: layerID, path: path, name: "\(layer.name) · \(spec.name)", spec: spec, property: property,
                                 startTime: layer.startTime, showsSpeed: speed)
        }
    }

    // MARK: Samples (from the renderer's sampler)

    /// The curve's value at composition time `time`: one number of `value(at:)`, or for the speed graph
    /// the matching number of `velocity(at:)` (a spatial property's speed is the velocity's length).
    static func sample(_ item: GraphProperty, dimension: Int?, at time: MediaTime) -> Double {
        let local = time - item.startTime
        if item.showsSpeed {
            let velocity = item.property.velocity(at: local)
            guard let dimension else { return velocity.reduce(0) { $0 + $1 * $1 }.squareRoot() }
            return dimension < velocity.count ? velocity[dimension] : 0
        }
        guard let components = item.property.value(at: local).components else { return 0 }
        return components[min(dimension ?? 0, components.count - 1)]
    }

    /// The times a curve is sampled at across the visible range: every `step` points, plus each key's
    /// time and the instant before it (so steps and corners land exactly).
    static func sampleTimes(_ item: GraphProperty, layout: TimelineLayout, step: CGFloat) -> [MediaTime] {
        let visible = layout.visibleRange
        var times: [MediaTime] = []
        var x: CGFloat = 0
        while x <= layout.timeWidth {
            times.append(layout.time(atX: x))
            x += step
        }
        let tick = MediaTime(ticks: 1)
        for key in item.property.keyframes {
            let t = item.startTime + key.time
            if t >= visible.start && t <= visible.end {
                times.append(t - tick)
                times.append(t)
            }
        }
        times.sort()
        return times
    }

    /// The value range a scale needs to show every curve on it over the keyed span (plus 10% room).
    static func fittedRanges(_ items: [GraphProperty], layout: TimelineLayout, keysOnly: Set<KeyframeLocator>? = nil) -> [GraphScaleKey: ClosedRange<Double>] {
        var ranges: [GraphScaleKey: ClosedRange<Double>] = [:]
        for item in items where item.isGraphable {
            guard let first = item.property.keyframes.first, let last = item.property.keyframes.last else { continue }
            var low = Double.infinity, high = -Double.infinity
            let span = (last.time - first.time).seconds
            let steps = span > 0 ? 200 : 1
            // Fitting a selection looks only at the selected keys; fitting everything samples each curve.
            let times: [MediaTime]
            if let keysOnly, !keysOnly.isEmpty {
                times = item.property.keyframes
                    .filter { keysOnly.contains(KeyframeLocator(layerID: item.layerID, path: item.path, keyframeID: $0.id)) }
                    .map { item.startTime + $0.time }
            } else {
                times = (0...steps).map { item.startTime + first.time + MediaTime(seconds: span * Double($0) / Double(steps)) }
            }
            for dimension in item.dimensions {
                for t in times {
                    let v = sample(item, dimension: dimension, at: t)
                    if v.isFinite { low = min(low, v); high = max(high, v) }
                }
            }
            guard low.isFinite, high.isFinite else { continue }
            let key = item.scaleKey
            if let existing = ranges[key] { low = min(low, existing.lowerBound); high = max(high, existing.upperBound) }
            ranges[key] = low...high
        }
        for (key, range) in ranges {
            var low = range.lowerBound, high = range.upperBound
            if key.speed { low = min(low, 0); high = max(high, 0) }
            if high - low < 1e-9 { low -= 1; high += 1 }
            let pad = (high - low) * 0.1
            ranges[key] = (low - pad)...(high + pad)
        }
        return ranges
    }

    // MARK: Points and handles

    static func points(_ items: [GraphProperty], geometry: GraphGeometry) -> [GraphPoint] {
        var result: [GraphPoint] = []
        for (p, item) in items.enumerated() {
            for dimension in item.dimensions {
                for (i, key) in item.property.keyframes.enumerated() {
                    let t = item.startTime + key.time
                    let value: Double
                    if item.showsSpeed {
                        // At a key the speed graph shows the outgoing speed (the incoming one at the last key).
                        value = i == item.property.keyframes.count - 1 && i > 0
                            ? sample(item, dimension: dimension, at: t - MediaTime(ticks: 1)) : sample(item, dimension: dimension, at: t)
                    } else {
                        value = key.value.components.map { $0[min(dimension ?? 0, $0.count - 1)] } ?? 0
                    }
                    result.append(GraphPoint(key: KeyframeLocator(layerID: item.layerID, path: item.path, keyframeID: key.id), keyIndex: i,
                                             dimension: dimension, property: p,
                                             point: CGPoint(x: geometry.layout.x(for: t), y: geometry.y(value, item.scaleKey))))
                }
            }
        }
        return result
    }

    /// Handles of Bézier sides: in the value graph a handle reaches `influence·Δt` in time and its slope
    /// is the speed; in the speed graph it reaches the same distance and its height is the speed.
    static func handles(_ items: [GraphProperty], geometry: GraphGeometry, onlyFor selected: Set<KeyframeLocator>?) -> [GraphHandle] {
        var result: [GraphHandle] = []
        for (p, item) in items.enumerated() where item.isGraphable {
            // A spatial property's value graph has no handles (its speed eases along the path).
            if item.property.isSpatial && !item.showsSpeed { continue }
            let keys = item.property.keyframes
            for (i, key) in keys.enumerated() {
                let locator = KeyframeLocator(layerID: item.layerID, path: item.path, keyframeID: key.id)
                if let selected, !selected.contains(locator) { continue }
                for side in [GraphSide.incoming, .outgoing] {
                    let neighbour = side == .incoming ? i - 1 : i + 1
                    guard keys.indices.contains(neighbour) else { continue }
                    let interpolation = side == .incoming ? key.interpolationIn : key.interpolationOut
                    guard interpolation == .bezier else { continue }
                    if side == .incoming && keys[neighbour].interpolationOut == .hold { continue }
                    let span = abs((keys[neighbour].time - key.time).seconds)
                    guard span > 0 else { continue }
                    for dimension in item.dimensions {
                        let eases = side == .incoming ? key.easeIn : key.easeOut
                        guard !eases.isEmpty else { continue }
                        let ease = eases[min(dimension ?? 0, eases.count - 1)]
                        let influence = min(max(ease.influence, 0), 1)
                        let direction: Double = side == .incoming ? -1 : 1
                        let t0 = item.startTime + key.time
                        let handleTime = t0 + MediaTime(seconds: direction * influence * span)
                        let anchorValue: Double, handleValue: Double
                        if item.showsSpeed {
                            anchorValue = ease.speed
                            handleValue = ease.speed
                        } else {
                            let v0 = key.value.components.map { $0[min(dimension ?? 0, $0.count - 1)] } ?? 0
                            anchorValue = v0
                            handleValue = v0 + direction * ease.speed * influence * span
                        }
                        let anchor = CGPoint(x: geometry.layout.x(for: t0), y: geometry.y(anchorValue, item.scaleKey))
                        let point = CGPoint(x: geometry.layout.x(for: handleTime), y: geometry.y(handleValue, item.scaleKey))
                        result.append(GraphHandle(key: locator, keyIndex: i, side: side, dimension: dimension, property: p, anchor: anchor, point: point))
                    }
                }
            }
        }
        return result
    }

    // MARK: Handle drags → TemporalEase

    /// The ease a value-graph handle dragged to (`time`, `value`) means, for a key at (`keyTime`,
    /// `keyValue`) whose segment on that side lasts `span` seconds. The handle's reach in time is the
    /// influence (0.1%…100% of the segment) and its slope the speed.
    static func easeFromValueHandle(keyTime: Double, keyValue: Double, span: Double, side: GraphSide, time: Double, value: Double,
                                    previousSpeed: Double) -> TemporalEase {
        let reach = side == .outgoing ? time - keyTime : keyTime - time
        let influence = min(max(reach / max(span, 1e-12), 0.001), 1)
        guard reach > span * 1e-4 else { return TemporalEase(influence: influence, speed: previousSpeed) }
        let rise = side == .outgoing ? value - keyValue : keyValue - value
        return TemporalEase(influence: influence, speed: rise / reach)
    }

    /// The ease a speed-graph handle dragged to (`time`, `speed`) means: reach is influence, height is speed.
    static func easeFromSpeedHandle(keyTime: Double, span: Double, side: GraphSide, time: Double, speed: Double) -> TemporalEase {
        let reach = side == .outgoing ? time - keyTime : keyTime - time
        return TemporalEase(influence: min(max(reach / max(span, 1e-12), 0.001), 1), speed: speed)
    }

    /// True when a key's two sides move together: both Bézier with the same speeds (continuous).
    static func sidesAreJoined(_ key: Keyframe) -> Bool {
        key.interpolationIn == .bezier && key.interpolationOut == .bezier && key.easeIn.count == key.easeOut.count
            && zip(key.easeIn, key.easeOut).allSatisfy { abs($0.speed - $1.speed) <= 1e-9 * max(1, abs($0.speed)) }
    }

    /// `eases` with entry `dimension` replaced (a single shared entry is first split per dimension).
    static func replacing(_ eases: [TemporalEase], dimension: Int?, count: Int, with ease: TemporalEase) -> [TemporalEase] {
        guard let dimension, count > 1 else { return [ease] }
        var list = eases.count == count ? eases : [TemporalEase](repeating: eases.first ?? TemporalEase(), count: count)
        list[min(dimension, count - 1)] = ease
        return list
    }

    /// Only the speed of entry `dimension` (or all) set to `speed`, influences kept.
    static func withSpeed(_ eases: [TemporalEase], dimension: Int?, count: Int, speed: Double) -> [TemporalEase] {
        guard let dimension, count > 1 else { return eases.map { TemporalEase(influence: $0.influence, speed: speed) } }
        var list = eases.count == count ? eases : [TemporalEase](repeating: eases.first ?? TemporalEase(), count: count)
        list[min(dimension, count - 1)].speed = speed
        return list
    }
}

// MARK: - Keyframe icons

/// The shape a key's side draws with: After Effects' linear diamond, Bézier hourglass, hold square,
/// auto-Bézier circle.
enum KeyIconShape: Hashable { case diamond, hourglass, square, circle }

struct KeyIcon: Hashable {
    var left: KeyIconShape
    var right: KeyIconShape
    var isRoving: Bool

    /// A key whose handles Auto Bézier chose draws as a circle (`Keyframe.isAutoBezier`; setting an
    /// ease or dragging a handle makes it an ordinary Bézier).
    init(_ key: Keyframe) {
        isRoving = key.isRoving
        let auto = key.isAutoBezier
        func shape(_ interpolation: KeyInterpolation) -> KeyIconShape {
            switch interpolation {
            case .linear: .diamond
            case .bezier: auto ? .circle : .hourglass
            case .hold: .square
            }
        }
        left = shape(key.interpolationIn)
        right = shape(key.interpolationOut)
    }
}
