// OWNER: Timeline workstream (B1). Waveform rows: an audio-bearing layer's row group Audio ▸ Waveform
// (LL, or twirling it open) shows the layer's own audible contribution — `EngineServices.layerWaveform`
// for the visible range at the time canvas's device-pixel columns — drawn in the timeline's Metal canvas.
// Fetches happen only for waveform rows that are on screen; each layer keeps one result, keyed by what
// its sound depends on (the layer's audio-relevant content), the range and the column count; a new
// request for a layer (the view scrolled or zoomed) cancels the one before, and a row that leaves the
// screen has its request cancelled.
import Foundation
import PhasmaCore
import PhasmaEngine

enum WaveformRows {
    static let group = PropertyPath(["audio", "waveform"])
    static let picture = group.appending("picture")
    /// A waveform row is three rows tall.
    static var height: CGFloat { Theme.Timeline.rowHeight * 3 }

    /// The tree with Audio ▸ Waveform added on a layer that can make sound.
    static func adding(to tree: [PropertyNode], for layer: Layer) -> [PropertyNode] {
        guard layer.hasAudioProperties else { return tree }
        return tree.map { node in
            guard node.path == PropertyPath(["audio"]) else { return node }
            var audio = node
            let row = PropertyNode(path: picture, name: "Waveform", content: .property(PropertySpec(id: "picture", name: "Waveform", kind: .number,
                                                                                                      defaultValue: .number(0), isAnimatable: false)))
            audio.children.append(PropertyNode(path: group, name: "Waveform", children: [row]))
            return audio
        }
    }
}

/// What a layer's sound depends on, as the waveform sees it: compared, never trusted by id alone.
struct WaveformContent: Equatable {
    var source: LayerSource
    var startTime: MediaTime, inPoint: MediaTime, outPoint: MediaTime
    var stretch: Double
    var isTimeRemapEnabled: Bool
    var timeRemap: AnimatedProperty
    var levels: AnimatedProperty
    var isAudible: Bool
    /// The file (with its interpretation) or the nested composition the layer plays.
    var asset: MediaAsset?
    var nested: Composition?

    init(_ layer: Layer, in project: Project) {
        source = layer.source
        startTime = layer.startTime; inPoint = layer.inPoint; outPoint = layer.outPoint
        stretch = layer.stretch
        isTimeRemapEnabled = layer.isTimeRemapEnabled
        timeRemap = layer.timeRemap
        levels = layer.audioLevels
        isAudible = layer.switches.isAudible
        asset = layer.source.assetID.flatMap(project.asset)
        nested = layer.source.compositionID.flatMap(project.composition)
    }
}

/// One layer's waveform request and result.
@MainActor
final class WaveformCache {
    struct Request: Equatable {
        var content: WaveformContent
        var range: TimeRange
        var columns: Int
    }

    typealias Source = @Sendable (_ layerID: UUID, _ compositionID: UUID, _ project: Project, _ range: TimeRange, _ columns: Int) async -> [[WaveformColumn]]

    private struct Entry {
        var request: Request
        var columns: [[WaveformColumn]]?
        var task: Task<Void, Never>?
    }

    private var entries: [UUID: Entry] = [:]
    /// Requests started and cancelled, for tests.
    private(set) var started = 0
    private(set) var cancelled = 0
    var source: Source
    /// Called on the main actor when a result arrives (the panel redraws the time canvas).
    var onResult: (() -> Void)?

    init(source: @escaping Source) { self.source = source }

    /// The waveform for `request` if it has arrived; otherwise starts fetching it (cancelling the
    /// layer's previous request) and returns nil.
    func columns(for layerID: UUID, request: Request, compositionID: UUID, project: Project) -> [[WaveformColumn]]? {
        if let entry = entries[layerID], entry.request == request {
            return entry.columns
        }
        if let task = entries[layerID]?.task { task.cancel(); cancelled += 1 }
        started += 1
        let source = self.source
        let task = Task { [weak self] in
            let result = await source(layerID, compositionID, project, request.range, request.columns)
            guard !Task.isCancelled else { return }
            guard let self, var entry = self.entries[layerID], entry.request == request else { return }
            entry.columns = result
            entry.task = nil
            self.entries[layerID] = entry
            self.onResult?()
        }
        entries[layerID] = Entry(request: request, columns: nil, task: task)
        return nil
    }

    /// Cancels the requests of layers whose waveform isn't on screen (keeping arrived results).
    func keepOnly(_ layerIDs: Set<UUID>) {
        for (id, entry) in entries where !layerIDs.contains(id) {
            if let task = entry.task {
                task.cancel()
                cancelled += 1
                entries[id] = nil
            }
        }
    }

    var pendingCount: Int { entries.values.filter { $0.task != nil }.count }
}

extension TimelinePanelView {
    /// Draws a waveform row: each channel a band of min–max bars, one per device-pixel column.
    func drawWaveform(_ w: inout SceneWriter, row: TimelineRow, layer: Layer, rect: CGRect, composition: Composition, palette p: TimelinePalette) {
        w.rect(rect, fill: p.layerLane, alpha: 0.6)
        w.hairline(y: rect.maxY - 1, from: 0, to: rect.width, color: p.line)
        let scale = w.scale
        let columns = Int((timeWidth * scale).rounded())
        guard columns > 0 else { return }
        // Column i covers the time under device pixel i of the canvas (silence before 0 and past the layer).
        let range = TimeRange(start: metrics.time(atX: 0), end: metrics.time(atX: timeWidth))
        let request = WaveformCache.Request(content: WaveformContent(layer, in: shownProject), range: range, columns: columns)
        drawnWaveformLayers.insert(layer.id)
        guard let channels = waveforms.columns(for: layer.id, request: request, compositionID: composition.id, project: shownProject),
              !channels.isEmpty else { return }
        let band = (rect.height - 4) / CGFloat(channels.count)
        for (c, channel) in channels.enumerated() {
            let mid = rect.minY + 2 + band * (CGFloat(c) + 0.5)
            w.hairline(y: mid, from: 0, to: rect.width, color: p.gridLine)
            let half = band / 2 - 1
            let width = 1 / scale
            for (i, column) in channel.enumerated() where column.max > column.min || column.max != 0 {
                let top = mid - CGFloat(min(max(column.max, -1), 1)) * half
                let bottom = mid - CGFloat(min(max(column.min, -1), 1)) * half
                w.rect(CGRect(x: CGFloat(i) / scale, y: top, width: width, height: max(bottom - top, width)), fill: p.waveform)
            }
        }
    }
}
