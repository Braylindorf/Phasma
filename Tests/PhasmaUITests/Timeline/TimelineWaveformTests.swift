// OWNER: Timeline workstream (B1). Waveform rows: fetched only for rows on screen, for the visible range
// at the canvas's device-pixel columns, kept while nothing they depend on changes, cancelled when the
// view moves on or the row leaves the screen, and drawn from hand-built columns (the engine's service
// is another workstream's, so the source is injected here).
import AppKit
import Foundation
import Synchronization
import Testing
import PhasmaCore
@testable import PhasmaUI

@MainActor
@Suite struct TimelineWaveformTests {
    final class Calls: Sendable {
        let log = Mutex<[(UUID, TimeRange, Int)]>([])
        var count: Int { log.withLock { $0.count } }
        var last: (UUID, TimeRange, Int)? { log.withLock { $0.last } }
    }

    func scene(slow: Bool = false) throws -> (TimelineHarness, UUID, Calls) {
        var composition = TimelineDemo.makeComposition()
        let footage = Layer(name: "Voice", source: .footage(assetID: UUID()), outPoint: composition.duration)
        composition.insertLayer(footage)
        let h = try TimelineHarness(composition)
        let calls = Calls()
        h.panel.waveforms.source = { layer, _, _, range, columns in
            calls.log.withLock { $0.append((layer, range, columns)) }
            if slow { try? await Task.sleep(for: .seconds(60)) }
            // Two channels: a ramp and its negative.
            return [(0..<columns).map { WaveformColumn(min: -Float($0 % 10) / 10, max: Float($0 % 10) / 10) },
                    (0..<columns).map { _ in WaveformColumn(min: -0.5, max: 0.5) }]
        }
        return (h, footage.id, calls)
    }

    func settle(_ h: TimelineHarness) async {
        for _ in 0..<1000 where h.panel.waveforms.pendingCount > 0 { await Task.yield() }
    }

    @Test func llShowsTheWaveformAndOnlyVisibleRowsFetch() async throws {
        let (h, voice, calls) = try scene()
        _ = h.panel.measureFrame()
        #expect(h.panel.waveforms.started == 0) // no waveform row shown yet
        h.panel.revealWaveforms(layers: [voice])
        let row = try #require(h.panel.rows.firstIndex { $0.layerID == voice && $0.path == WaveformRows.picture })
        #expect(h.panel.rows[row].height == WaveformRows.height)
        let empty = h.panel.timeCanvas.lastSceneInstanceCount
        _ = h.panel.measureFrame()
        #expect(h.panel.waveforms.started == 1)
        await settle(h)
        #expect(calls.count == 1)
        let (layer, range, columns) = try #require(calls.last)
        #expect(layer == voice && columns == Int((h.panel.timeWidth * 2).rounded()))
        #expect(range.start == h.panel.metrics.time(atX: 0) && range.end == h.panel.metrics.time(atX: h.panel.timeWidth))
        _ = h.panel.measureFrame()
        // Drawn from the result, and not fetched again.
        #expect(calls.count == 1)
        #expect(h.panel.timeCanvas.lastSceneInstanceCount > empty + columns)
        if let dir = ProcessInfo.processInfo.environment["PHASMA_TIMELINE_SNAPSHOTS"], let image = h.panel.snapshotImage() {
            try NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: dir).appendingPathComponent("waveform.png"))
        }
    }

    @Test func zoomingRefetchesAndCancelsWhatIsObsolete() async throws {
        let (h, voice, _) = try scene(slow: true)
        h.panel.revealWaveforms(layers: [voice])
        _ = h.panel.measureFrame()
        #expect(h.panel.waveforms.started == 1 && h.panel.waveforms.pendingCount == 1)
        h.panel.zoomIn()
        _ = h.panel.measureFrame()
        #expect(h.panel.waveforms.started == 2 && h.panel.waveforms.cancelled == 1)
        // The row scrolled out of view: its request is cancelled and nothing more is fetched.
        h.panel.outline.reveal = [:]
        h.panel.outline.expandedLayers = []
        h.panel.outlineDidChange()
        _ = h.panel.measureFrame()
        #expect(h.panel.waveforms.cancelled == 2 && h.panel.waveforms.pendingCount == 0 && h.panel.waveforms.started == 2)
    }

    @Test func changingTheLayersSoundRefetchesAndRedraws() async throws {
        let (h, voice, calls) = try scene()
        h.panel.revealWaveforms(layers: [voice])
        _ = h.panel.measureFrame()
        await settle(h)
        let requests = h.panel.activity.timeRequests
        h.session.editComposition("Levels") { $0.updateLayer(voice) { $0.audioLevels = .vec2(-6, -6) } }
        #expect(h.panel.activity.timeRequests > requests)
        _ = h.panel.measureFrame()
        #expect(h.panel.waveforms.started == 2)
        await settle(h)
        #expect(calls.count == 2)
    }
}
