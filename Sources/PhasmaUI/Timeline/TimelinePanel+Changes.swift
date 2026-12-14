// OWNER: Timeline workstream (B1). Following the session's changes: one `SessionChange` per edit and per
// drag step, turned into the rows to rebuild and the canvases to redraw — none when nothing the panel
// shows changed (an Effect Controls scrub of a property the timeline doesn't reveal redraws nothing).
import Foundation
import PhasmaCore
import PhasmaEngine

/// What the timeline did while following the session — exclusive counts and main-thread time for the
/// bench (B2's) and the tests. Nothing here overlaps another panel's numbers.
public struct TimelineActivity: Hashable, Sendable {
    /// Session changes followed.
    public var changes = 0
    /// Changes that needed the full refresh (a structural change, another composition, a selection).
    public var fullRefreshes = 0
    /// Changes after which no canvas needed redrawing.
    public var quietChanges = 0
    /// Layers whose rows were rebuilt because their rows came out different.
    public var rowUpdates = 0
    /// Frame requests for the outline canvas and the time canvas.
    public var outlineRequests = 0
    public var timeRequests = 0
    /// Status updates from the engine that left the cache strip as drawn.
    public var cacheStripSkips = 0
    /// Cache strip checks (one per burst of engine status reports) and reads of the engine's cache
    /// states (a check reads once; a frame drawn after a check reuses what it read).
    public var cacheStripChecks = 0
    public var cacheStateReads = 0
    /// Main-thread time spent following changes (not drawing: see `drawTime`).
    public var changeTime: Duration = .zero
    /// Frames each canvas drew (on screen, or off screen for tests and snapshots).
    public var outlineFramesDrawn = 0
    public var timeFramesDrawn = 0
    /// Main-thread time the canvases spent building, encoding and committing frames on screen.
    public var drawTime: Duration = .zero

    public init() {}
}

/// The cache strip as drawn: which frames, where, in which states.
struct CacheStripFacts: Equatable {
    var first: Int
    var states: [FrameCacheState]
    var pointsPerSecond: Double
    var start: MediaTime
    var width: CGFloat
}

/// Which canvases a change needs redrawn.
struct TimelineDamage: Equatable {
    var outline = false
    var time = false
    static let both = TimelineDamage(outline: true, time: true)
}

extension TimelinePanelView {
    /// One change from `session.observeChanges`.
    func sessionDidChange(_ change: SessionChange) {
        BenchProbe.measure("timeline change") {
            let started = ContinuousClock.now
            defer { changeActivity.changeTime += ContinuousClock.now - started }
            changeActivity.changes += 1
            // An edit can change which frames are cached: the next frame reads the engine again.
            freshCacheStrip = nil
            let composition = session.composition
            let previous = shownComposition
            guard let previous, let composition, composition.id == shownCompositionIDForChanges, !hasPendingRowRebuild,
                  isShowingSessionSelection else {
                changeActivity.fullRefreshes += 1
                refresh()
                return
            }
            let damage = CompositionDamage.of(change, old: previous, new: composition)
            if damage.isEverything {
                changeActivity.fullRefreshes += 1
                refresh()
                return
            }
            adopt(project: session.project, composition: composition)
            guard !damage.isEmpty else {
                changeActivity.quietChanges += 1
                return
            }
            let redraw: TimelineDamage
            switch updateRowsIncrementally(from: previous, to: composition, layers: Set(damage.layers.keys)) {
            case .needsRebuild:
                rebuildRows()
                redraw = .both
            case .replaced:
                changeActivity.rowUpdates += 1
                redraw = .both
            case .unchanged:
                updateAnimatedValueFlag()
                redraw = canvasDamage(damage, old: previous, new: composition)
            }
            if !redraw.outline && !redraw.time { changeActivity.quietChanges += 1 }
            requestFrames(outline: redraw.outline, time: redraw.time)
        }
    }

    /// Which canvases show something `damage` changed, with the rows as they are. A layer that changed
    /// beyond its property values redraws both. A property change redraws what shows it: its own row
    /// (value and keys), a group row or collapsed layer row whose key summary moved, the graph when it
    /// shows the property; and any visible row whose property has an expression shows a value that
    /// may have changed (expressions can read anything).
    func canvasDamage(_ damage: CompositionDamage, old: Composition, new: Composition) -> TimelineDamage {
        var result = TimelineDamage()
        for (_, edit) in damage.layers where edit == .other { return .both }
        if showsGraphEditor {
            let selection = displayedSelectionForGraph
            for id in damage.layers.keys where selection.layerIDs.contains(id) || selection.properties.contains(where: { $0.layerID == id }) {
                result.time = true
            }
        }
        for index in metrics.visibleRows {
            if result.outline && result.time { break }
            let row = rows[index]
            guard new.layers.indices.contains(row.layerIndex) else { continue }
            let layer = new.layers[row.layerIndex]
            let changed = damage.changedProperties(of: row.layerID) ?? []
            switch row.kind {
            case .layer:
                guard !changed.isEmpty, !row.isExpanded, let before = old.layer(row.layerID) else { continue }
                if changed.contains(where: { keyTimes(before, $0) != keyTimes(layer, $0) }) { result.time = true }
            case .group:
                guard !changed.isEmpty, let before = old.layer(row.layerID) else { continue }
                let inside = changed.filter { $0.hasPrefix(row.path) }
                if inside.contains(where: { keyTimes(before, $0) != keyTimes(layer, $0) }) { result.time = true }
            case .property where row.path == WaveformRows.picture:
                if changed.contains(.audioLevels) || changed.contains(.timeRemap) { result.time = true }
            case .property:
                let own = changed.contains(row.path)
                guard own || (!damage.layers.isEmpty && layer.property(at: row.path)?.expression != nil) else { continue }
                if own, let before = old.layer(row.layerID), before.property(at: row.path)?.keyframes != layer.property(at: row.path)?.keyframes {
                    result.time = true
                }
                if !result.outline {
                    let facts = propertyRowFacts(row, layer: layer, composition: new, evaluator: session.preview.evaluator, time: currentTime)
                    if facts == nil || facts != drawnPropertyFacts[row.id] { result.outline = true }
                }
            case .expression:
                if changed.contains(row.path) {
                    result.outline = true
                    result.time = true
                } else if !damage.layers.isEmpty, layer.property(at: row.path)?.expression != nil {
                    result.outline = true
                }
            }
        }
        return result
    }

    private func keyTimes(_ layer: Layer, _ path: PropertyPath) -> [MediaTime] {
        (layer.property(at: path)?.keyframes ?? []).map { layer.startTime + $0.time }
    }

    /// The selection the graph editor draws from.
    var displayedSelectionForGraph: Selection { session.selection }

    /// The cache strip that would be drawn now.
    func cacheStripFacts(for composition: Composition) -> CacheStripFacts {
        let range = cacheStripRange(for: composition)
        let states = range.isEmpty ? [] : (cacheStatesOverride?(range) ?? session.preview.cacheStates(in: range))
        changeActivity.cacheStateReads += 1
        return CacheStripFacts(first: range.lowerBound, states: states, pointsPerSecond: pointsPerSecond, start: startTime, width: timeWidth)
    }

    /// The frames the cache strip covers now (the visible ones).
    func cacheStripRange(for composition: Composition) -> Range<Int> {
        let range = metrics.visibleRange
        let first = max(rate.frameIndex(at: max(range.start, .zero)), 0)
        let last = min(rate.frameIndex(at: range.end) + 1, composition.frameCount)
        return last > first ? first..<last : first..<first
    }
}
